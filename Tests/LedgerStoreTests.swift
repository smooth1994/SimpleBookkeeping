import XCTest
import UIKit
@testable import SimpleBookkeeping

final class LedgerStoreTests: XCTestCase {
    private var folder: URL!
    private var file: URL { folder.appendingPathComponent("test.sqlite3") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    func testCrossConnectionDeduplicationAndCorrection() async throws {
        let app = LedgerStore(file: file), share = LedgerStore(file: file)
        let entry = LedgerEntry(cents: 1800, merchant: "松间咖啡", fingerprint: "image A")
        _ = try await app.entries(in: entry.date)
        _ = try await share.entries(in: entry.date)
        var second = entry
        second.id = UUID()
        let another = second
        async let firstResult = app.save(entry, automatic: true)
        async let secondResult = share.save(another, automatic: true)
        let results = try await [firstResult, secondResult]
        XCTAssertEqual(results.filter { if case .duplicate = $0 { return true }; return false }.count, 1)
        let loaded = try await share.entries(in: entry.date)
        XCTAssertEqual(loaded.count, 1)
        var latest = try XCTUnwrap(loaded.first)
        latest.cents = 2300
        latest.date = try XCTUnwrap(Calendar.ledger.date(byAdding: .month, value: -1, to: entry.date))
        _ = try await app.save(latest, editing: true)
        let previousMonth = try await share.entries(in: latest.date)
        let thisMonth = try await share.entries(in: entry.date)
        XCTAssertEqual(previousMonth.first?.cents, 2300)
        XCTAssertTrue(thisMonth.isEmpty)
        try await share.delete(latest.id)
        let removed = try await app.existing(fingerprint: "image A")
        XCTAssertNil(removed)
    }

    func testSimilarAmountPromptsBeforeRecordingAgain() async throws {
        let store = LedgerStore(file: file)
        let first = LedgerEntry(cents: 600, fingerprint: "one")
        let next = LedgerEntry(cents: 600, fingerprint: "two")
        _ = try await store.save(first, automatic: true)
        guard case .similar = try await store.save(next, automatic: true) else { return XCTFail("新图同笔应提示") }
        _ = try await store.save(next)
        let entries = try await store.entries(in: first.date)
        XCTAssertEqual(entries.count, 2)
    }

    private func paymentImage() -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 950, height: 1200), format: format)
        return renderer.image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 950, height: 1200))
            for (index, line) in ["支付成功", "实付金额  ¥ 38.50", "商户名称  松间咖啡", "交易时间  2025-05-03 12:31:02"].enumerated() {
                (line as NSString).draw(at: CGPoint(x: 60, y: 180 + 160 * index), withAttributes: [
                    .font: UIFont.systemFont(ofSize: index == 1 ? 62 : 48, weight: .medium), .foregroundColor: UIColor.black
                ])
            }
        }
    }

    func testPhotoProviderAndVisionToDatabase() async throws {
        let store = LedgerStore(file: file)
        let provider = NSItemProvider(object: paymentImage())
        let data = try await ReceiptScanner.imageData(from: provider)
        let result = try await ReceiptScanner.importImage(data, store: store)
        guard case let .recorded(entry) = result else {
            if case let .review(review) = result { XCTFail("\(review.reason) \(review.entry)") }
            else { XCTFail("Unexpected duplicate") }
            return
        }
        XCTAssertEqual(entry.cents, 3850)
        XCTAssertEqual(entry.merchant, "松间咖啡")
        XCTAssertEqual(Calendar.ledger.component(.year, from: entry.date), 2025)
        let again = try await ReceiptScanner.importImage(data, store: LedgerStore(file: file))
        guard case .duplicate(let existing) = again else { return XCTFail("同一张图片不应重复入账") }
        XCTAssertEqual(entry.id, existing.id)
    }
}

extension LedgerStoreTests {
    func testBatchPartialImportAndConcurrentRetry() async throws {
        let app = LedgerStore(file: file), share = LedgerStore(file: file)
        let now = try XCTUnwrap(Calendar.ledger.date(from: DateComponents(year: 2026, month: 12, day: 24)))
        let drafts = ReceiptParser.parseList(["城市地铁 -3.00", "12月23日 19:25", "城市地铁 -3.00", "12月23日 08:53",
                                              "小林 +6.00", "12月22日 18:46"].map { ReceiptLine(text: $0) }, now: now)
        let initial = try await app.reviewBatch(drafts, imageKey: "statement")
        XCTAssertEqual(Set(initial.compactMap(\.entry.fingerprint)).count, 3)
        let first = try XCTUnwrap(initial.first?.entry)
        let before = try await app.entries(in: first.date)
        XCTAssertTrue(before.isEmpty)
        var edited = first
        edited.note = "晚班"
        _ = try await app.saveBatch([edited])

        let retry = try await share.reviewBatch(drafts, imageKey: "statement")
        XCTAssertEqual(retry.map(\.recorded), [true, false, false])
        XCTAssertEqual(retry.first?.entry.note, "晚班")
        XCTAssertEqual(retry.map(\.selected), [false, false, true])
        // Explicitly confirm the second fare despite its similarity to the first.
        async let fromApp = app.saveBatch(initial.map(\.entry))
        async let fromShare = share.saveBatch(retry.map(\.entry))
        let results = try await [fromApp, fromShare]
        XCTAssertEqual(results.flatMap { $0 }.count, 2)
        let entries = try await share.entries(in: first.date)
        XCTAssertEqual(entries.count, 3)
        let days = LedgerDay.group(entries)
        XCTAssertEqual(days.map(\.totals.expense), [600, 0])
        XCTAssertEqual(days.map(\.totals.income), [0, 600])
        XCTAssertEqual(entries.first?.note, "晚班")
    }

    func testBatchRejectsInvalidAmountBeforeSaving() async throws {
        let store = LedgerStore(file: file)
        let valid = LedgerEntry(cents: 500, fingerprint: "A:0")
        do {
            _ = try await store.saveBatch([valid, LedgerEntry(cents: 0, fingerprint: "A:1")])
            XCTFail("不应保存无效金额")
        } catch LedgerError.invalidAmount {}
        let entries = try await store.entries(in: valid.date)
        XCTAssertTrue(entries.isEmpty)
    }

    func testBatchRollsBackIfSecondInsertFails() async throws {
        let store = LedgerStore(file: file)
        let first = LedgerEntry(cents: 100, fingerprint: "A:0")
        var conflict = first
        conflict.fingerprint = "A:1"
        do {
            _ = try await store.saveBatch([first, conflict])
            XCTFail("主键冲突应回滚整批记录")
        } catch {
            let entries = try await store.entries(in: first.date)
            XCTAssertTrue(entries.isEmpty)
        }
    }

    private func statementImage(rows: [(String, String, String)] = [
        ("城市地铁", "-3.00", "12月23日 18:45"), ("小林转账", "+28.50", "12月23日 18:45")
    ]) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 1100, height: 650), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1100, height: 650))
            for (index, pair) in rows.enumerated() {
                let y = 90 + index * 280
                let style: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 54), .foregroundColor: UIColor.black]
                (pair.0 as NSString).draw(at: CGPoint(x: 140, y: y), withAttributes: style)
                (pair.1 as NSString).draw(at: CGPoint(x: 840, y: y), withAttributes: style)
                (pair.2 as NSString).draw(at: CGPoint(x: 140, y: y + 92), withAttributes: style)
            }
        }
    }

    func testVisionStatementRequiresReviewBeforeSaving() async throws {
        let store = LedgerStore(file: file)
        let result = try await ReceiptScanner.importImage(XCTUnwrap(statementImage().pngData()), store: store)
        guard case .batch(let batch) = result else { return XCTFail("多笔账单应先核对") }
        XCTAssertEqual(batch.items.map(\.entry.cents), [300, 2850])
        XCTAssertEqual(batch.items.map(\.entry.direction), [.expense, .income])
        let date = try XCTUnwrap(batch.items.first?.entry.date)
        let before = try await store.entries(in: date)
        XCTAssertTrue(before.isEmpty)
    }

    @MainActor
    func testOrderedPhotoSelectionWithDuplicateAndUnreadableImage() async throws {
        let store = LedgerStore(file: file)
        let payment = NSItemProvider(object: paymentImage())
        let statement = NSItemProvider(object: statementImage())
        let broken = NSItemProvider(item: Data([0, 1, 2]) as NSData, typeIdentifier: "public.png")
        var steps: [Int] = []
        let batch = try await ReceiptScanner.reviewPhotos([payment, broken, statement, payment], store: store) {
            steps.append($0)
        }
        XCTAssertEqual(steps, [1, 2, 3, 4])
        XCTAssertEqual(batch.photos.map(\.items.count), [1, 0, 2, 0])
        XCTAssertEqual(batch.items.map(\.entry.cents), [3850, 300, 2850])
        XCTAssertEqual(batch.photos.map { $0.preview != nil }, [true, false, true, false])
        XCTAssertTrue(batch.photos[1].message?.contains("读取失败") == true)
        XCTAssertTrue(batch.photos[3].message?.contains("第 1 张") == true)
        let first = try XCTUnwrap(batch.items.first)
        let pending = try await store.entries(in: first.entry.date)
        XCTAssertTrue(pending.isEmpty)
        let saved = try await store.saveBatch(batch.items.map(\.entry))
        XCTAssertEqual(saved.count, 3)
        let same = try await ReceiptScanner.imageData(from: payment)
        guard case .duplicate(let recorded) = try await ReceiptScanner.importImage(same, store: store) else {
            return XCTFail("批量保存的凭证不应被单张导入重复记账")
        }
        XCTAssertEqual(recorded.id, first.entry.id)
        let repeated = try await ReceiptScanner.reviewPhotos([statement, payment], store: store) { _ in }
        XCTAssertTrue(repeated.items.allSatisfy { $0.recorded && !$0.selected })
    }

    @MainActor
    func testCancelMultiPhotoScanLeavesNoEntries() async throws {
        let store = LedgerStore(file: file)
        let providers = [NSItemProvider(object: paymentImage()), NSItemProvider(object: statementImage())]
        let task = Task {
            try await ReceiptScanner.reviewPhotos(providers, store: store) { step in
                if step == 2 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do {
            _ = try await task.value
            XCTFail("取消后不应进入核对页")
        } catch is CancellationError {}
        let month = try XCTUnwrap(Calendar.ledger.date(from: DateComponents(year: 2025, month: 5)))
        let entries = try await store.entries(in: month)
        XCTAssertTrue(entries.isEmpty)
    }
}

extension LedgerStoreTests {
    func testMeituanAndTransferScreenshotGroupsByPrintedDate() async throws {
        let store = LedgerStore(file: file)
        let image = statementImage(rows: [("美团外卖", "-23.50", "12月20日 19:23"), ("转账", "+58.00", "12月18日 15:05")])
        let result = try await ReceiptScanner.importImage(XCTUnwrap(image.pngData()), store: store)
        guard case .batch(let batch) = result else { return XCTFail("应识别两笔账单") }
        let entries = try await store.saveBatch(batch.items.map(\.entry))
        let december = try XCTUnwrap(entries.first?.date)
        let days = LedgerDay.group(try await store.entries(in: december))
        XCTAssertEqual(days.map { Calendar.ledger.component(.month, from: $0.date) }, [12, 12])
        XCTAssertEqual(days.map { Calendar.ledger.component(.day, from: $0.date) }, [20, 18])
        XCTAssertEqual(days.map(\.totals.expense), [2350, 0])
        XCTAssertEqual(days.map(\.totals.income), [0, 5800])
    }
}

final class ExpenseReportTests: XCTestCase {
    func testMonthAndCategoryFiltersAndMerchantRanking() throws {
        let calendar = Calendar.ledger
        let start = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 1)))
        let end = try XCTUnwrap(calendar.date(byAdding: .month, value: 1, to: start))
        let last = end.addingTimeInterval(-1)
        let rows = [
            LedgerEntry(cents: 500, merchant: "商家甲", category: .dining, date: start),
            LedgerEntry(cents: 1000, merchant: "商家乙", category: .transit, date: start),
            LedgerEntry(cents: 600, merchant: "商家甲", category: .shopping, date: start),
            LedgerEntry(cents: 300, category: .dining, date: last),
            LedgerEntry(direction: .income, cents: 900, merchant: "商家甲", category: .dining, date: start),
            LedgerEntry(cents: 100, category: .dining, date: end),
            LedgerEntry(cents: 200, category: .dining, date: start.addingTimeInterval(-1))
        ]
        let report = ExpenseReport(month: last, entries: rows)
        XCTAssertEqual(report.total, 2400)
        XCTAssertEqual(report.count, 4)
        XCTAssertEqual(report.categories.map(\.cents), [1000, 800, 600])
        XCTAssertEqual(report.categories.reduce(0) { $0 + $1.share }, 1, accuracy: 0.0001)
        let dining = report.group(for: .category(.dining))
        XCTAssertEqual(dining.entries.map(\.date), [last, start])
        XCTAssertEqual(dining.cents, 800)
        XCTAssertEqual(report.merchants.map(\.filter), [.merchant("商家甲"), .merchant("商家乙")])
        XCTAssertEqual(report.group(for: .merchant("商家甲")).cents, 1100)
        let empty = ExpenseReport(month: start, entries: [rows[4]])
        XCTAssertEqual(empty.count, 0)
        XCTAssertTrue(empty.categories.isEmpty)
        XCTAssertTrue(empty.merchants.isEmpty)
        XCTAssertEqual(empty.group(for: .category(.dining)).share, 0)
    }

    @MainActor
    func testOverviewLimitsRankingAndRefreshesAfterEditing() throws {
        let month = Date()
        let entries = (1...12).map { LedgerEntry(cents: Int64($0), merchant: "商家\($0)", category: .daily, date: month) }
        let report = ExpenseReport(month: month, entries: entries)
        let overview = ExpenseReportController(report: report) {}
        overview.loadViewIfNeeded()
        XCTAssertEqual(overview.tableView.numberOfSections, 2)
        XCTAssertEqual(overview.tableView.numberOfRows(inSection: 0), 1)
        XCTAssertEqual(overview.tableView.numberOfRows(inSection: 1), 10)
        let detail = ExpenseReportController(report: report, filter: .category(.daily)) {}
        detail.loadViewIfNeeded()
        XCTAssertEqual(detail.tableView.numberOfRows(inSection: 0), 12)
        let empty = ExpenseReport(month: month, entries: [])
        detail.update(empty)
        overview.update(empty)
        XCTAssertEqual(detail.tableView.numberOfSections, 0)
        XCTAssertEqual(overview.tableView.numberOfSections, 0)
    }
}

extension LedgerStoreTests {
    func testCategoryUpdatesRespectFractionalTimestampsAndConcurrentDateEdits() async throws {
        let store = LedgerStore(file: file)
        let entries = (1...20).map { offset in
            LedgerEntry(cents: 300, merchant: "城市地铁",
                        date: Date(timeIntervalSince1970: 1_798_123_412 + Double(offset) / 1000000))
        }
        _ = try await store.saveBatch(entries)
        let saved = try await store.search(LedgerQuery())
        let suggestions = await store.categorySuggestions(for: saved)
        var changed = try XCTUnwrap(saved.first)
        changed.date = changed.date.addingTimeInterval(60)
        _ = try await store.save(changed, editing: true)
        let count = try await store.applyCategorySuggestions(suggestions)
        XCTAssertEqual(count, entries.count - 1)
        let unchanged = try await store.search(LedgerQuery(category: .other))
        XCTAssertEqual(unchanged, [changed])
    }

    func testHistoricalSuggestionsRequireConfirmationAndPreserveEdits() async throws {
        let store = LedgerStore(file: file)
        let entries = [
            LedgerEntry(cents: 2200, merchant: "美团平台商户", fingerprint: "old-photo:0"),
            LedgerEntry(cents: 100, merchant: "小林", note: "微信红包"),
            LedgerEntry(cents: 2500, merchant: "京东商城", category: .daily),
            LedgerEntry(cents: 300, merchant: "未知商户"),
            LedgerEntry(cents: 700, merchant: "蜜雪冰城"),
            LedgerEntry(cents: 2000, merchant: "中铁网络")
        ]
        _ = try await store.saveBatch(entries)
        let original = try await store.search(LedgerQuery())
        let suggestions = await store.categorySuggestions(for: original)
        XCTAssertEqual(Set(suggestions.map(\.merchant)), ["美团平台商户", "小林", "蜜雪冰城", "中铁网络"])
        let unconfirmed = try await store.search(LedgerQuery(category: .other))
        XCTAssertEqual(unconfirmed.count, 5)
        var edited = entries[4]
        edited.category = .shopping
        _ = try await store.save(edited, editing: true)
        try await store.delete(entries[5].id)
        let count = try await store.applyCategorySuggestions(suggestions.filter { $0.id != entries[1].id })
        XCTAssertEqual(count, 1)
        var expected = try XCTUnwrap(original.first { $0.id == entries[0].id })
        expected.category = .dining
        let saved = try await store.existing(fingerprint: "old-photo:0")
        XCTAssertEqual(saved, expected)
        let remaining = try await store.search(LedgerQuery(category: .other))
        XCTAssertEqual(Set(remaining.map(\.id)), [entries[1].id, entries[3].id])
        let shopping = try await store.search(LedgerQuery(category: .shopping))
        XCTAssertEqual(shopping.map(\.id), [edited.id])
        let all = try await store.search(LedgerQuery())
        XCTAssertEqual(all.count, 5)
    }
}

extension LedgerStoreTests {
    func testLongStatementAcrossTileBoundaries() async throws {
        let store = LedgerStore(file: file)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        // Put the merchant and its timestamp on opposite sides of a tile boundary.
        let positions = [18, 560, 1150, 1736, 2250]
        let image = UIGraphicsImageRenderer(size: CGSize(width: 420, height: 2352), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 420, height: 2352))
            for (i, top) in positions.enumerated() {
                let credit = i == 2
                let style: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 18, weight: .medium), .foregroundColor: UIColor.black
                ]
                ("城市地铁" as NSString).draw(at: CGPoint(x: 86, y: top), withAttributes: style)
                var price = style
                if credit { price[.foregroundColor] = UIColor.orange }
                ((credit ? "+12.00" : "-3.00") as NSString).draw(at: CGPoint(x: 327, y: top), withAttributes: price)
                ("11月23日 1\(i):15" as NSString).draw(at: CGPoint(x: 86, y: top + 33),
                    withAttributes: [.font: UIFont.systemFont(ofSize: 16), .foregroundColor: UIColor.lightGray])
            }
        }
        var steps: [Int] = []
        let result = try await ReceiptScanner.importImage(XCTUnwrap(image.pngData()), store: store) { part, _ in
            steps.append(part)
        }
        guard case .batch(let batch) = result else { return XCTFail("长图应进入多笔核对页") }
        XCTAssertGreaterThan(steps.count, 1)
        XCTAssertEqual(steps, Array(0..<steps.count).map { $0 + 1 })
        let entries = batch.items.map(\.entry)
        XCTAssertEqual(entries.map(\.cents), [300, 300, 1200, 300, 300])
        XCTAssertEqual(entries.map(\.direction), [.expense, .expense, .income, .expense, .expense])
        XCTAssertEqual(entries.map { Calendar.ledger.component(.hour, from: $0.date) }, [10, 11, 12, 13, 14])
        XCTAssertEqual(Set(entries.compactMap(\.fingerprint)).count, positions.count)
        let before = try await store.search(LedgerQuery())
        XCTAssertTrue(before.isEmpty)
    }
}

extension LedgerStoreTests {
    func testLocalStoreOpensWithoutAppGroup() async throws {
        let url = try LedgerStore.localFile()
        let expected = try XCTUnwrap(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
        XCTAssertEqual(url, expected.appendingPathComponent("ledger.db"))
        XCTAssertNil(Bundle.main.object(forInfoDictionaryKey: "LedgerAppGroup"))
        _ = try await LedgerStore().entries(in: Date())
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    func testReopeningSandboxLedgerPreservesEntries() async throws {
        let local = try LedgerStore.localFile().deletingLastPathComponent()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: local) }
        let url = local.appendingPathComponent("ledger.db")
        let entry = LedgerEntry(cents: 750, merchant: "测试商户", category: .shopping, fingerprint: "sandbox-test")
        _ = try await LedgerStore(file: url).save(entry)
        let another = LedgerStore(file: url)
        let stored = try await another.entries(in: entry.date)
        XCTAssertEqual(stored.map(\.id), [entry.id])
        XCTAssertEqual(stored.map(\.cents), [750])
        let duplicate = try await another.existing(fingerprint: "sandbox-test")
        XCTAssertEqual(duplicate?.merchant, entry.merchant)
    }

    @MainActor
    func testOpeningImageFromFilesRequestsReview() async throws {
        let url = folder.appendingPathComponent("账单.png")
        try XCTUnwrap(paymentImage().pngData()).write(to: url)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let home = LedgerHome()
        home.openImages([url])
        XCTAssertEqual(home.pendingImages, [url])
        window.rootViewController = home
        window.isHidden = false
        defer { window.isHidden = true }
        for _ in 0..<250 where home.presentedViewController == nil {
            try await Task.sleep(nanoseconds: 40_000_000)
        }
        let nav = try XCTUnwrap(home.presentedViewController as? UINavigationController)
        XCTAssertTrue(nav.topViewController is BatchReviewController)
        XCTAssertEqual(nav.modalPresentationStyle, .fullScreen)
        XCTAssertTrue(home.pendingImages.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }
}

extension LedgerStoreTests {
    func testAnnualReportUsesLocalYearAndSeparatesDirections() async throws {
        let store = LedgerStore(file: file)
        let calendar = Calendar.ledger
        let leapDay = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 2, day: 29)))
        let year = try XCTUnwrap(calendar.dateInterval(of: .year, for: leapDay))
        _ = try await store.saveBatch([
            LedgerEntry(cents: 900, category: .dining, date: year.start.addingTimeInterval(-1)),
            LedgerEntry(cents: 101, category: .transfer, date: year.start),
            LedgerEntry(cents: 100, category: .dining, date: leapDay),
            LedgerEntry(cents: 199, category: .transfer, date: year.end.addingTimeInterval(-1)),
            LedgerEntry(direction: .income, cents: 99, category: .transfer, date: leapDay),
            LedgerEntry(direction: .income, cents: 50, category: .other, date: year.start),
            LedgerEntry(direction: .income, cents: 500, category: .salary, date: year.end)
        ])
        let report = try await store.annualReport(for: leapDay)
        XCTAssertEqual(report.totals.expense, 400)
        XCTAssertEqual(report.totals.income, 149)
        XCTAssertEqual(report.totals.balance, -251)
        XCTAssertEqual(report.sections.map(\.direction), [.expense, .income])
        let expenses = try XCTUnwrap(report.sections.first)
        XCTAssertEqual(expenses.groups.map(\.category), [.transfer, .dining])
        XCTAssertEqual(expenses.groups.map(\.cents), [300, 100])
        XCTAssertEqual(expenses.groups.map(\.count), [2, 1])
        let income = try XCTUnwrap(report.sections.last)
        XCTAssertEqual(income.groups.map(\.category), [.transfer, .other])
        XCTAssertEqual(income.groups.map(\.cents), [99, 50])
        let outgoing = try await store.search(LedgerQuery(year: leapDay, direction: .expense, category: .transfer))
        let incoming = try await store.search(LedgerQuery(year: leapDay, direction: .income, category: .transfer))
        XCTAssertEqual(outgoing.map(\.cents), [199, 101])
        XCTAssertEqual(incoming.map(\.cents), [99])
        let outside = try await store.search(LedgerQuery(year: leapDay, direction: .income, category: .salary))
        XCTAssertTrue(outside.isEmpty)
        let next = try await store.annualReport(for: year.end)
        XCTAssertEqual(next.sections.map(\.direction), [.income])
        XCTAssertEqual(next.totals.balance, 500)
        let later = try XCTUnwrap(calendar.date(byAdding: .year, value: 1, to: year.end))
        let empty = try await store.annualReport(for: later)
        XCTAssertTrue(empty.sections.isEmpty)
        XCTAssertEqual(empty.totals.balance, 0)
    }

    @MainActor
    func testAnnualReportFromSidebarAndYearNavigation() async throws {
        let store = LedgerStore(file: file)
        let date = try XCTUnwrap(Calendar.ledger.date(from: DateComponents(year: 2025, month: 6, day: 1)))
        let previous = try XCTUnwrap(Calendar.ledger.date(byAdding: .year, value: -1, to: date))
        var entries = [LedgerEntry(cents: 1, category: .other, date: previous)]
        for month in 1...12 {
            let day = try XCTUnwrap(Calendar.ledger.date(from: DateComponents(year: 2025, month: month, day: 5)))
            entries.append(LedgerEntry(cents: 125_000, category: .daily, date: day))
            entries.append(LedgerEntry(cents: 40_000, category: .dining, date: day))
            entries.append(LedgerEntry(cents: 35_000, category: .transit, date: day))
            entries.append(LedgerEntry(direction: .income, cents: 300_000, category: .salary, date: day))
        }
        entries.append(LedgerEntry(direction: .income, cents: 400_000, category: .transfer, date: date))
        _ = try await store.saveBatch(entries)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }

        func find(_ view: UIView, _ name: String) -> UIView? {
            if view.accessibilityIdentifier == name || view.accessibilityLabel == name { return view }
            for child in view.subviews {
                if let match = find(child, name) { return match }
            }
            return nil
        }
        let menu = LedgerFiles(month: date, store: store) { _, _ in XCTFail("查看年度账单不应触发导入或导出") }
        menu.open(in: host)
        let annual = try XCTUnwrap(find(menu.view, "年度账单") as? UIControl)
        let export = try XCTUnwrap(find(menu.view, "导出数据"))
        XCTAssertTrue(annual.superview === export.superview)
        XCTAssertLessThan(annual.frame.maxY, export.frame.minY)
        // Let the host finish appearing and the drawer slide into place.
        try await Task.sleep(nanoseconds: 300_000_000)
        annual.sendActions(for: .touchUpInside)
        let nav = try XCTUnwrap(host.presentedViewController as? UINavigationController)
        let screen = try XCTUnwrap(nav.topViewController as? AnnualReportController)
        let table = try XCTUnwrap(screen.tableView)
        let header = try XCTUnwrap(table.tableHeaderView)
        let balance = try XCTUnwrap(find(header, "annualBalance") as? UILabel)
        func waitForBalance(_ value: String) async throws {
            for _ in 0..<150 {
                if balance.text == value && nav.transitionCoordinator == nil { break }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            XCTAssertEqual(balance.text, value)
            window.layoutIfNeeded()
        }
        try await waitForBalance("¥16,000.00")
        XCTAssertEqual((find(header, "annualExpense") as? UILabel)?.text, "24,000.00")
        XCTAssertEqual((find(header, "annualIncome") as? UILabel)?.text, "¥40,000.00")
        XCTAssertEqual(table.numberOfSections, 2)
        guard table.numberOfSections == 2 else { return }
        XCTAssertEqual(table.numberOfRows(inSection: 0), 3)
        XCTAssertEqual(table.numberOfRows(inSection: 1), 2)
        let salary = screen.tableView(table, cellForRowAt: IndexPath(row: 0, section: 1))
        XCTAssertTrue(salary.accessibilityLabel?.contains("90%") == true)
        let daily = screen.tableView(table, cellForRowAt: IndexPath(row: 0, section: 0))
        XCTAssertTrue(daily.accessibilityLabel?.contains("62.5%") == true)
        XCTAssertTrue(daily.accessibilityLabel?.contains("12 笔") == true)

        XCTAssertTrue(table.allowsSelection)
        XCTAssertEqual(salary.accessibilityHint, "查看收入明细")
        XCTAssertEqual(daily.accessibilityHint, "查看支出明细")
        for (section, title, total) in [(1, "工资收入明细", "36,000.00"), (0, "生活支出明细", "15,000.00")] {
            screen.tableView(table, didSelectRowAt: IndexPath(row: 0, section: section))
            for _ in 0..<150 {
                if nav.topViewController is AnnualCategoryDetailController && nav.transitionCoordinator == nil { break }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            let detail = try XCTUnwrap(nav.topViewController as? AnnualCategoryDetailController, title)
            detail.loadViewIfNeeded()
            for _ in 0..<150 {
                if detail.tableView.numberOfSections == 12 && nav.transitionCoordinator == nil { break }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            XCTAssertEqual(detail.title, title)
            XCTAssertEqual(detail.tableView.numberOfSections, 12)
            let summary = try XCTUnwrap(detail.tableView.tableHeaderView as? UILabel)
            XCTAssertTrue(summary.text?.contains(total) == true)
            nav.popViewController(animated: true)
            for _ in 0..<150 {
                try await Task.sleep(nanoseconds: 20_000_000)
                if nav.topViewController === screen && nav.transitionCoordinator == nil && screen.view.window != nil { break }
            }
            XCTAssertTrue(nav.topViewController === screen)
        }

        let back = try XCTUnwrap(find(header, "上一年") as? UIButton)
        let forward = try XCTUnwrap(find(header, "下一年") as? UIButton)
        back.sendActions(for: .touchUpInside)
        try await waitForBalance("−¥0.01")
        XCTAssertEqual(table.numberOfSections, 1)
        forward.sendActions(for: .touchUpInside)
        forward.sendActions(for: .touchUpInside)
        try await waitForBalance("¥0.00")
        XCTAssertEqual(table.numberOfSections, 0)
        XCTAssertNotNil(table.tableFooterView)

        let selector = try XCTUnwrap(find(header, "selectedYear") as? UIButton)
        selector.sendActions(for: .touchUpInside)
        let pickerNav = try XCTUnwrap(screen.presentedViewController as? UINavigationController)
        let chooser = try XCTUnwrap(pickerNav.topViewController as? PeriodChooser)
        let picker = try XCTUnwrap(chooser.view.subviews.compactMap { $0 as? UIStackView }.first?
            .arrangedSubviews.compactMap { $0 as? UIPickerView }.first)
        XCTAssertEqual(picker.numberOfComponents, 1)
        let selected = picker.selectedRow(inComponent: 0)
        XCTAssertEqual(chooser.pickerView(picker, titleForRow: selected, forComponent: 0), "2026 年")
        picker.selectRow(selected - 1, inComponent: 0, animated: false)
        for _ in 0..<100 where pickerNav.transitionCoordinator != nil { try await Task.sleep(nanoseconds: 20_000_000) }
        let confirm = try XCTUnwrap(chooser.navigationItem.rightBarButtonItem)
        UIApplication.shared.sendAction(try XCTUnwrap(confirm.action), to: confirm.target, from: confirm, for: nil)
        try await waitForBalance("¥16,000.00")
        XCTAssertNil(table.tableFooterView)
    }
}
