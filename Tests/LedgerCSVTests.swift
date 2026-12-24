import XCTest
import UIKit
@testable import SimpleBookkeeping

final class LedgerCSVTests: XCTestCase {
    private var directory: URL!
    private var store: LedgerStore!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = LedgerStore(file: directory.appendingPathComponent("test.db"))
    }

    override func tearDownWithError() throws {
        store = nil
        try FileManager.default.removeItem(at: directory)
    }

    func testRoundTripAllMonthsAndFields() async throws {
        let rows = [
            LedgerEntry(cents: 123456, merchant: "宝安, \"咖啡\" ☕️", category: .dining,
                        date: Date(timeIntervalSince1970: 1_700_000_000.1234), note: "第一行\r\n第二行\n最后一行 ", fingerprint: "img:1"),
            LedgerEntry(direction: .income, cents: 1, merchant: "小林", category: .transfer,
                        date: Date(timeIntervalSince1970: 1_800_000_000), note: "'备注")
        ]
        _ = try await store.saveBatch(rows)
        let original = try await store.search(LedgerQuery())
        let file = try await LedgerCSV.export(store: store)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        XCTAssertEqual(file.pathExtension, "csv")
        XCTAssertTrue(try Data(contentsOf: file).starts(with: [0xEF, 0xBB, 0xBF]))
        let fresh = LedgerStore(file: directory.appendingPathComponent("fresh.db"))
        let preview = try await LedgerCSV.read(file, store: fresh)
        XCTAssertEqual(preview.entries, original)
        let before = try await fresh.search(LedgerQuery())
        XCTAssertTrue(before.isEmpty)
        _ = try await preview.save(to: fresh)
        let restored = try await fresh.search(LedgerQuery())
        XCTAssertEqual(restored, original)
        let repeatImport = try await LedgerCSV.read(file, store: fresh)
        XCTAssertEqual(repeatImport.skipped, 2)
        XCTAssertTrue(repeatImport.entries.isEmpty)
    }

    func testExternalCSVWithReorderedColumnsAndQuotedAmounts() async throws {
        let line = "支出,美团单车,\"1,234.50\",2026/01/02 08:35,\"含,逗号\""
        let data = Data("收支,商家,金额（元）,时间,备注\n\(line)\n\(line)\n收入,小林,23,2026-01-03,微信红包".utf8)
        let preview = try await LedgerCSV.preview(data, store: store)
        XCTAssertEqual(preview.entries.map(\.cents), [123450, 2300])
        XCTAssertEqual(preview.entries.map(\.category), [.transit, .redPacket])
        XCTAssertEqual(preview.entries.first?.note, "含,逗号")
        XCTAssertEqual(preview.skipped, 1)
        _ = try await preview.save(to: store)
        let again = try await LedgerCSV.preview(data, store: store)
        XCTAssertEqual(again.skipped, 3)
    }

    func testPreservesDifferentIDsAndRechecksDuplicatesAfterPreview() async throws {
        let entry = LedgerEntry(cents: 300, merchant: "地铁", category: .transit)
        var second = entry
        second.id = UUID()
        let csv = LedgerCSV.encode([entry, second, entry])
        let preview = try await LedgerCSV.preview(csv, store: store)
        XCTAssertEqual(preview.skipped, 1)
        XCTAssertEqual(preview.entries.count, 2)
        var edited = entry
        edited.note = "已更正"
        _ = try await store.save(edited)
        let saved = try await preview.save(to: store)
        XCTAssertEqual(saved.map(\.id), [second.id])
        let all = try await store.search(LedgerQuery())
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(all.first(where: { $0.id == entry.id })?.note, "已更正")
    }

    func testInvalidRowsAbortBeforeWriting() async throws {
        let header = "日期,收支,金额,分类\n2025-10-21,收入,12.34,工资\n"
        for row in ["2025-02-29,支出,30,交通", "2025-11-12,转出,20,餐饮", "2025-11-11,支出,0,交通",
                    "2025-11-12,支出,1.234,其他", "2025-11-12,支出,2,不存在", "2025-11-12,支出,1",
                    "2025-11-12,支出,1,\"其他", "2025-11-12,支出,1,\"其他\"x"] {
            do {
                _ = try await LedgerCSV.preview(Data((header + row).utf8), store: store)
                XCTFail(row)
            } catch let error as CSVFailure { XCTAssertTrue(error.message.contains("第 3 行"), error.message) }
        }
        let rows = try await store.search(LedgerQuery())
        XCTAssertTrue(rows.isEmpty)
        for data in [Data(), Data([0xFF, 0x23]), Data("日期,金额,备注\n".utf8), Data("日期,收支,金额,金额\n".utf8)] {
            XCTAssertThrowsError(try LedgerCSV.decode(data))
        }
    }

    func testEmptyExportIsATemplateAndNonCSVIsRejected() async throws {
        let url = try await LedgerCSV.export(store: store)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains("日期,收支,金额,分类,商家,备注"))
        XCTAssertThrowsError(try LedgerCSV.decode(Data(text.utf8)))
        do {
            _ = try await LedgerCSV.read(directory.appendingPathComponent("test.txt"), store: store)
            XCTFail("不应接受其他文件类型")
        } catch is CSVFailure {}
    }

    func testSpreadsheetTextProtectionAndUnicodeRoundTrip() throws {
        for value in ["=2+2", "+123", "-1", "@abc", "'=1", "  =test", "  汉字,😀\"\" "] {
            let row = LedgerEntry(cents: 119, merchant: value, note: value)
            let csv = LedgerCSV.encode([row])
            let decoded = try XCTUnwrap(LedgerCSV.decode(csv).first)
            XCTAssertEqual(decoded.merchant, value)
            XCTAssertEqual(decoded.note, value)
            if value == "=2+2" { XCTAssertTrue(String(decoding: csv, as: UTF8.self).contains("\"'=2+2\"")) }
        }
    }
}

extension LedgerCSVTests {
    @MainActor
    func testSidebarAndCSVPreview() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let home = LedgerHome()
        window.rootViewController = home
        window.isHidden = false
        defer { window.isHidden = true }

        func find(_ view: UIView, _ name: String) -> UIView? {
            if view.accessibilityIdentifier == name || view.accessibilityLabel == name { return view }
            for child in view.subviews {
                if let result = find(child, name) { return result }
            }
            return nil
        }
        func waitForScreen<T: UIViewController>(_ type: T.Type) async throws -> T {
            for _ in 0..<250 {
                if let page = home.presentedViewController as? T,
                   page.viewIfLoaded?.window != nil, !page.isBeingPresented, page.transitionCoordinator == nil {
                    // Files controls its own presentation style on iOS.
                    if page is UIDocumentPickerViewController {
                        XCTAssertTrue(page.presentingViewController === home)
                    } else {
                        XCTAssertEqual(page.modalPresentationStyle, .fullScreen)
                    }
                    return page
                }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            return try XCTUnwrap(home.presentedViewController as? T)
        }
        window.layoutIfNeeded()
        home.view.layoutIfNeeded()
        let title = try XCTUnwrap(find(home.view, "ledgerMenu") as? UIButton)
        let point = title.convert(CGPoint(x: title.bounds.midX, y: title.bounds.midY), to: window)
        XCTAssertTrue(window.hitTest(point, with: nil) === title)
        title.sendActions(for: .touchUpInside)
        let drawer = try XCTUnwrap(home.children.first as? LedgerFiles)
        let version = try XCTUnwrap(find(drawer.view, "ledgerVersion") as? UILabel)
        let expected = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        XCTAssertTrue(version.text?.contains(expected) == true)
        let close = try XCTUnwrap(find(drawer.view, "关闭菜单") as? UIButton)
        close.sendActions(for: .touchUpInside)
        for _ in 0..<100 where drawer.parent != nil { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertNil(drawer.parent)

        let callback = expectation(description: "确认后收到最新月份")
        let menu = LedgerFiles(store: store) { date, message in
            XCTAssertEqual(Calendar.ledger.component(.month, from: date ?? .distantPast), 12)
            XCTAssertTrue(message.contains("已导入 2 笔"))
            callback.fulfill()
        }
        menu.open(in: home)
        let export = try XCTUnwrap(find(menu.view, "导出数据") as? UIControl)
        export.sendActions(for: .touchUpInside)
        let savePicker = try await waitForScreen(UIDocumentPickerViewController.self)
        await withCheckedContinuation { continuation in
            savePicker.dismiss(animated: false) { continuation.resume() }
        }
        menu.documentPickerWasCancelled(savePicker)
        let open = try XCTUnwrap(find(menu.view, "导入数据") as? UIControl)
        open.sendActions(for: .touchUpInside)
        let openPicker = try await waitForScreen(UIDocumentPickerViewController.self)
        let url = directory.appendingPathComponent("账单示例.csv")
        let data = "日期,收支,金额,分类,商家,备注\n2026-12-23 09:00,支出,6,餐饮,街角早餐,早餐\n2026-12-22 15:30,收入,200,转账,小林,还款\n2026-12-22 15:30,收入,200,转账,小林,还款"
        try Data(data.utf8).write(to: url)
        menu.documentPicker(openPicker, didPickDocumentsAt: [url])
        let nav = try await waitForScreen(UINavigationController.self)
        let preview = try XCTUnwrap(nav.topViewController as? CSVPreview)
        XCTAssertEqual(preview.tableView.numberOfRows(inSection: 0), 2)
        let before = try await store.search(LedgerQuery())
        XCTAssertTrue(before.isEmpty)
        let button = try XCTUnwrap(preview.navigationItem.rightBarButtonItem)
        UIApplication.shared.sendAction(try XCTUnwrap(button.action), to: button.target, from: button, for: nil)
        await fulfillment(of: [callback], timeout: 5)
        let after = try await store.search(LedgerQuery())
        XCTAssertEqual(after.map(\.cents), [600, 20000])
    }
}
