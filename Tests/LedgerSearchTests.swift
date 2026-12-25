import XCTest
import UIKit
import PhotosUI
@testable import SimpleBookkeeping

final class LedgerSearchTests: XCTestCase {
    private var directory: URL!
    private var store: LedgerStore!
    private var december: Date!
    private var january: Date!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = LedgerStore(file: directory.appendingPathComponent("ledger.db"))
        december = try XCTUnwrap(Calendar.ledger.date(from: DateComponents(year: 2025, month: 12, day: 31, hour: 23, minute: 59)))
        january = december.addingTimeInterval(60)
    }

    override func tearDownWithError() throws {
        store = nil
        try FileManager.default.removeItem(at: directory)
    }

    private func seed() async throws {
        _ = try await store.saveBatch([
            LedgerEntry(cents: 1500, merchant: "街角咖啡", category: .dining, date: december, note: "早餐"),
            LedgerEntry(cents: 300, merchant: "城市地铁", category: .transit, date: january, note: "通勤"),
            LedgerEntry(cents: 150, merchant: "街角咖啡", category: .dining, date: january.addingTimeInterval(60), note: "下午茶"),
            LedgerEntry(direction: .income, cents: 1500, merchant: "街角咖啡", category: .refund, date: january.addingTimeInterval(120), note: "早餐退款")
        ])
    }

    func testCrossMonthSearchAndTotals() async throws {
        try await seed()
        let all = try await store.search(LedgerQuery())
        XCTAssertEqual(all.map(\.cents), [1500, 150, 300, 1500])
        let rows = try await store.search(LedgerQuery(text: " 咖啡  早餐 "))
        XCTAssertEqual(rows.map(\.direction), [.income, .expense])
        XCTAssertEqual(LedgerDay.group(rows).count, 2)
        XCTAssertEqual(LedgerTotals(rows).income, 1500)
        XCTAssertEqual(LedgerTotals(rows).expense, 1500)
    }
}

extension LedgerSearchTests {
    func testExactAmountInFenWithCurrencyAndText() async throws {
        try await seed()
        for text in ["15", "１５．００", "￥15.00", "¥15", "15元", "早餐 15"] {
            let rows = try await store.search(LedgerQuery(text: text))
            XCTAssertEqual(rows.map(\.cents), [1500, 1500], text)
        }
        let small = try await store.search(LedgerQuery(text: "1.5"))
        XCTAssertEqual(small.map(\.cents), [150])
        let large = try await store.search(LedgerQuery(text: "1500"))
        XCTAssertTrue(large.isEmpty)
    }

    func testCompoundFiltersRespectMonthBoundaries() async throws {
        try await seed()
        let rows = try await store.search(LedgerQuery(text: "咖啡", month: january, direction: .expense, category: .dining))
        XCTAssertEqual(rows.map(\.cents), [150])
        let previous = try await store.search(LedgerQuery(month: december))
        XCTAssertEqual(previous.map(\.date), [december])
        let income = try await store.search(LedgerQuery(direction: .income, category: .refund))
        XCTAssertEqual(income.map(\.cents), [1500])
        let none = try await store.search(LedgerQuery(text: "通勤", direction: .income))
        XCTAssertTrue(none.isEmpty)
        let transit = try await store.search(LedgerQuery(text: "交通"))
        XCTAssertEqual(transit.map(\.merchant), ["城市地铁"])
    }

    func testLiteralSpecialCharactersAndCase() async throws {
        try await seed()
        _ = try await store.save(LedgerEntry(cents: 900, merchant: "O'Neil_CAFE", date: january, note: "10%优惠!"))
        for text in ["%", "_", "!", "O'Neil", "cafe", "10%优惠!"] {
            let rows = try await store.search(LedgerQuery(text: text))
            XCTAssertEqual(rows.map(\.cents), [900], text)
        }
        let all = try await store.search(LedgerQuery(text: "   "))
        XCTAssertEqual(all.count, 5)
    }

    func testResultsAfterReclassificationAndDeletion() async throws {
        try await seed()
        let filter = LedgerQuery(text: "地铁", direction: .expense)
        let before = try await store.search(filter)
        var row = try XCTUnwrap(before.first)
        row.direction = .income
        row.date = december
        _ = try await store.save(row, editing: true)
        let removed = try await store.search(filter)
        XCTAssertTrue(removed.isEmpty)
        let moved = try await store.search(LedgerQuery(month: december, direction: .income))
        XCTAssertEqual(moved.first?.id, row.id)
        try await store.delete(row.id)
        let final = try await store.search(LedgerQuery(text: "地铁"))
        XCTAssertTrue(final.isEmpty)
    }

    @MainActor
    private func find(_ view: UIView, _ id: String) -> UIView? {
        if view.accessibilityIdentifier == id { return view }
        for child in view.subviews {
            if let result = find(child, id) { return result }
        }
        return nil
    }

    @MainActor
    func testSearchInterfaceCombinesFiltersAndResets() async throws {
        try await seed()
        let screen = LedgerSearch(month: january, store: store) {}
        screen.loadViewIfNeeded()
        let table = try XCTUnwrap(find(screen.view, "searchResults") as? UITableView)
        let field = try XCTUnwrap(find(screen.view, "ledgerQuery") as? UISearchTextField)
        func waitForCount(_ number: Int) async throws {
            for _ in 0..<100 {
                let count = (0..<table.numberOfSections).reduce(0) { $0 + table.numberOfRows(inSection: $1) }
                if count == number { return }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            XCTFail("搜索结果未更新为 \(number) 笔")
        }
        func pick(_ id: String, _ label: String) throws {
            let button = try XCTUnwrap(find(screen.view, id) as? UIButton)
            let action = try XCTUnwrap(button.menu?.children.first { $0.title == label } as? UIAction)
            button.sendAction(action)
        }
        try await waitForCount(4)
        field.text = "地铁"
        field.sendActions(for: .editingChanged)
        field.text = "咖啡"
        field.sendActions(for: .editingChanged)
        try await waitForCount(3)
        try pick("directionFilter", "支出")
        try await waitForCount(2)
        try pick("monthFilter", january.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).year().month()))
        try await waitForCount(1)
        try pick("categoryFilter", "交通")
        try await waitForCount(0)
        let reset = try XCTUnwrap(screen.navigationItem.rightBarButtonItem)
        let action = try XCTUnwrap(reset.action)
        UIApplication.shared.sendAction(action, to: reset.target, from: reset, for: nil)
        try await waitForCount(4)
        XCTAssertTrue(field.text?.isEmpty == true)
        XCTAssertFalse(reset.isEnabled)
    }

    @MainActor
    func testEditingSearchResultUpdatesOnlyTheSelectedLedger() async throws {
        try await seed()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let home = try XCTUnwrap(scene.windows.first { $0.rootViewController is LedgerHome }?.rootViewController)
        let saved = expectation(description: "编辑后通知首页")
        let screen = LedgerSearch(month: january, store: store) { saved.fulfill() }
        let nav = UINavigationController(rootViewController: screen)
        await withCheckedContinuation { continuation in
            home.presentFullScreen(nav, animated: false) { continuation.resume() }
        }
        defer { home.dismiss(animated: false) }
        let table = try XCTUnwrap(find(screen.view, "searchResults") as? UITableView)
        for _ in 0..<100 where table.numberOfSections == 0 {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        guard table.numberOfSections == 2 else { return XCTFail("应显示两天的记录") }
        screen.tableView(table, didSelectRowAt: IndexPath(row: 0, section: 0))
        let editorNav = try XCTUnwrap(screen.presentedViewController as? UINavigationController)
        XCTAssertEqual(editorNav.modalPresentationStyle, .fullScreen)
        let editor = try XCTUnwrap(editorNav.topViewController as? EntryEditor)
        if let transition = editorNav.transitionCoordinator {
            await withCheckedContinuation { continuation in
                if !transition.animate(alongsideTransition: nil, completion: { _ in continuation.resume() }) {
                    continuation.resume()
                }
            }
        }
        let field = try XCTUnwrap(find(editor.view, "entryAmount") as? UITextField)
        XCTAssertEqual(field.text, "15.00")
        field.text = "12.35"
        let save = try XCTUnwrap(editor.navigationItem.rightBarButtonItem)
        UIApplication.shared.sendAction(try XCTUnwrap(save.action), to: save.target, from: save, for: nil)
        await fulfillment(of: [saved], timeout: 3)
        for _ in 0..<100 where screen.presentedViewController != nil || screen.view.window == nil {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertNil(screen.presentedViewController)
        let edited = try await store.search(LedgerQuery(text: "咖啡", direction: .income))
        XCTAssertEqual(edited.map(\.cents), [1235])
        let unchanged = try await store.search(LedgerQuery(text: "15"))
        XCTAssertEqual(unchanged.map(\.direction), [.expense])
    }
}

extension LedgerSearchTests {
    @MainActor
    func testDisplayNameAndFullScreenPresentation() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = try XCTUnwrap(scene.windows.first { $0.rootViewController is LedgerHome })
        let home = try XCTUnwrap(window.rootViewController as? LedgerHome)
        defer { home.dismiss(animated: false) }

        func presented(by parent: UIViewController) async throws -> UIViewController {
            // The system photo picker may finish loading after the presentation request.
            for _ in 0..<200 {
                if let screen = parent.presentedViewController, screen.viewIfLoaded?.window != nil,
                   !screen.isBeingPresented, screen.transitionCoordinator == nil {
                    XCTAssertEqual(screen.modalPresentationStyle, .fullScreen)
                    XCTAssertEqual(screen.view.bounds.size, window.bounds.size)
                    return screen
                }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            struct PresentationTimeout: Error {}
            throw PresentationTimeout()
        }

        func close(_ screen: UIViewController) async {
            await withCheckedContinuation { continuation in
                screen.dismiss(animated: false) { continuation.resume() }
            }
        }

        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String, "简记账")
        let button = try XCTUnwrap(find(home.view, "searchLedger") as? UIButton)
        button.sendActions(for: .touchUpInside)
        let searchNav = try await presented(by: home)
        let search = try XCTUnwrap((searchNav as? UINavigationController)?.topViewController as? LedgerSearch)
        let month = try XCTUnwrap(find(search.view, "monthFilter") as? UIButton)
        month.sendAction(try XCTUnwrap(month.menu?.children.last as? UIAction))
        let chooser = try await presented(by: searchNav)
        XCTAssertTrue((chooser as? UINavigationController)?.topViewController is PeriodChooser)
        await close(chooser)
        await close(searchNav)

        home.choosePhoto()
        let picker = try await presented(by: home)
        XCTAssertTrue(picker is PHPickerViewController)
        await close(picker)
    }
}

extension LedgerSearchTests {
    @MainActor
    func testManualClassificationRespectsExplicitSelection() throws {
        let editor = EntryEditor(entry: LedgerEntry(), draftOnly: true, onCancel: {}, onSaved: { _ in })
        let merchant = try XCTUnwrap(find(editor.view, "entryMerchant") as? UITextField)
        let category = try XCTUnwrap(find(editor.view, "entryCategory") as? UIButton)
        merchant.text = "美团单车"
        merchant.sendActions(for: .editingChanged)
        XCTAssertTrue(category.currentTitle?.contains("交通") == true)
        merchant.text = "京东商城"
        merchant.sendActions(for: .editingChanged)
        XCTAssertTrue(category.currentTitle?.contains("购物") == true)
        category.sendAction(try XCTUnwrap(category.menu?.children.first { $0.title == "生活" } as? UIAction))
        merchant.text = "美团酒店"
        merchant.sendActions(for: .editingChanged)
        XCTAssertTrue(category.currentTitle?.contains("生活") == true)
        for item in SimpleBookkeeping.Category.allCases {
            XCTAssertNotNil(UIImage(systemName: item.symbol), item.rawValue)
        }
    }
}

extension LedgerSearchTests {
    @MainActor
    func testReviewChangesOnlyCheckedOtherEntries() async throws {
        let rows = [
            LedgerEntry(cents: 2200, merchant: "美团平台商户", date: january),
            LedgerEntry(cents: 3600, merchant: "中铁网络", date: january.addingTimeInterval(60)),
            LedgerEntry(direction: .income, cents: 500, merchant: "微信红包", date: january.addingTimeInterval(120)),
            LedgerEntry(cents: 800, merchant: "小林", date: january.addingTimeInterval(180), note: "早餐"),
            LedgerEntry(cents: 3400, merchant: "待确认商家", date: january.addingTimeInterval(240))
        ]
        _ = try await store.saveBatch(rows)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let changed = expectation(description: "应用建议后刷新")
        let screen = LedgerSearch(month: january, store: store) { changed.fulfill() }
        let nav = UINavigationController(rootViewController: screen)
        window.rootViewController = nav
        window.isHidden = false
        defer { window.isHidden = true }
        let filter = try XCTUnwrap(find(screen.view, "categoryFilter") as? UIButton)
        filter.sendAction(try XCTUnwrap(filter.menu?.children.first { $0.title == "其他" } as? UIAction))
        let organize = try XCTUnwrap(find(screen.view, "reviewCategories") as? UIButton)
        for _ in 0..<100 where organize.isHidden {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertFalse(organize.isHidden)
        organize.sendActions(for: .touchUpInside)
        let review = try XCTUnwrap(nav.topViewController as? UITableViewController)
        for _ in 0..<100 where nav.transitionCoordinator != nil {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(review.tableView.numberOfRows(inSection: 0), 4)
        review.tableView(review.tableView, didSelectRowAt: IndexPath(row: 0, section: 0))
        let apply = try XCTUnwrap(review.navigationItem.rightBarButtonItem)
        XCTAssertEqual(apply.title, "应用 3 笔")
        UIApplication.shared.sendAction(try XCTUnwrap(apply.action), to: apply.target, from: apply, for: nil)
        await fulfillment(of: [changed], timeout: 3)
        let all = try await store.search(LedgerQuery())
        XCTAssertEqual(all.map(\.category), [.other, .other, .redPacket, .transit, .dining])
        XCTAssertEqual(all.map(\.cents), rows.reversed().map(\.cents))
    }
}
