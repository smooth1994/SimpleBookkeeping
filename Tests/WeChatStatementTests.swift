import XCTest
import UIKit
import ZIPFoundation
@testable import SimpleBookkeeping

final class WeChatStatementTests: XCTestCase {
    private var directory: URL!
    private var store: LedgerStore!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = LedgerStore(file: directory.appendingPathComponent("ledger.db"))
    }

    override func tearDownWithError() throws {
        store = nil
        try FileManager.default.removeItem(at: directory)
    }

    // Synthetic data only. Shared strings, inline strings, missing cells and long IDs
    // exercise the same code as WeChat's compressed export.
    private func workbook(rows: String, count: Int = 1) throws -> URL {
        let url = directory.appendingPathComponent(UUID().uuidString + ".xlsx")
        let archive = try Archive(url: url, accessMode: .create)
        func add(_ name: String, _ xml: String) throws {
            let data = Data(xml.utf8)
            try archive.addEntry(with: "xl/" + name + ".xml", type: .file, uncompressedSize: Int64(data.count),
                                 compressionMethod: .deflate) { position, length in
                data.subdata(in: Int(position)..<(Int(position) + length))
            }
        }
        try add("workbook", "<workbook><sheets><sheet name=\"Sheet1\"/></sheets></workbook>")
        let headers = ["交易时间", "交易类型", "交易对方", "商品", "收/支", "金额（元）", "支付方式", "当前状态", "交易单号", "商户单号", "备注"]
        let strings = headers + ["商户消费", "街角咖啡", "支出", "收入", "/", "已全额退款", "商户消费-退款"]
        try add("sharedStrings", "<sst>" + strings.map { "<si><t>\($0)</t></si>" }.joined() + "</sst>")
        let cells = zip("ABCDEFGHIJK", headers.indices).map { "<c r=\"\($0)18\" t=\"s\"><v>\($1)</v></c>" }.joined()
        try add("worksheets/sheet1", """
        <worksheet><sheetData>
        <row r="1"><c r="A1" t="inlineStr"><is><t>微信支付账单明细</t></is></c></row>
        <row r="7"><c r="A7" t="inlineStr"><is><t>共\(count)笔记录</t></is></c></row>
        <row r="18">\(cells)</row>\(rows)
        </sheetData></worksheet>
        """)
        return url
    }

    private func row(_ number: Int, id: String, direction: Int = 13, amount: String = "3.50") -> String {
        """
        <row r="\(number)">
        <c r="A\(number)"><v>46023.01467592592</v></c>
        <c r="B\(number)" t="s"><v>\(direction == 14 ? 17 : 11)</v></c>
        <c r="C\(number)" t="s"><v>12</v></c>
        <c r="D\(number)" t="inlineStr"><is><r><t>拿铁</t></r><r><t> &amp; 面包</t></r></is></c>
        <c r="E\(number)" t="s"><v>\(direction)</v></c>
        <c r="F\(number)"><v>\(amount)</v></c>
        <c r="H\(number)" t="s"><v>16</v></c>
        <c r="I\(number)" t="inlineStr"><is><t>\(id)</t></is></c>
        <c r="K\(number)" t="inlineStr"><is><t>早餐</t></is></c>
        </row>
        """
    }

    func testWeChatPreviewRefundNeutralAndDeduplication() async throws {
        let prefix = String(repeating: "9", count: 44)
        let xml = row(19, id: prefix + "1") + row(20, id: prefix + "2", direction: 14)
            + row(21, id: "3", direction: 15) + row(22, id: prefix + "1") + row(23, id: prefix + "3")
        let url = try workbook(rows: xml, count: 5)
        let preview = try await LedgerCSV.read(url, store: store)
        let before = try await store.search(LedgerQuery())
        XCTAssertTrue(before.isEmpty)
        XCTAssertEqual(preview.entries.map(\.category), [.dining, .refund, .dining])
        XCTAssertEqual(preview.skipped, 1)
        XCTAssertEqual(preview.weChat?.neutralCount, 1)
        XCTAssertEqual(preview.weChat?.neutralCents, 350)
        XCTAssertEqual(preview.weChat?.refunds, 1)
        let first = try XCTUnwrap(preview.entries.first)
        XCTAssertEqual(first.merchant, "街角咖啡")
        XCTAssertTrue(first.note.contains("拿铁 & 面包"))
        XCTAssertTrue(first.note.contains("早餐"))
        XCTAssertFalse(first.fingerprint?.contains(prefix) == true)
        XCTAssertEqual(first.date, ISO8601DateFormatter().date(from: "2026-01-01T00:21:08+08:00"))
        let saved = try await preview.save(to: store)
        XCTAssertEqual(LedgerTotals(saved).expense, 700)
        XCTAssertEqual(LedgerTotals(saved).income, 350)
        let repeatSave = try await preview.save(to: store)
        XCTAssertTrue(repeatSave.isEmpty)
        let overlapping = try workbook(rows: row(19, id: prefix + "1", amount: "2.80"))
        let again = try await LedgerCSV.read(overlapping, store: store)
        XCTAssertTrue(again.entries.isEmpty)
        XCTAssertEqual(again.skipped, 1)
    }

    func testBadInputAbortsWithOriginalSheetRow() async throws {
        let valid = row(19, id: "1")
        for bad in [row(27, id: "2", amount: "1.234"), row(27, id: "/"), row(27, id: "2", direction: 999),
                    row(27, id: "2").replacingOccurrences(of: "46023.01467592592", with: "NaN")] {
            let url = try workbook(rows: valid + bad, count: 2)
            XCTAssertThrowsError(try WeChatStatement.decode(url)) { error in
                XCTAssertTrue(error.localizedDescription.contains("第 27 行"), error.localizedDescription)
            }
        }
        let truncated = try workbook(rows: valid, count: 2)
        XCTAssertThrowsError(try WeChatStatement.decode(truncated))
        let corrupt = directory.appendingPathComponent("corrupt.xlsx")
        try Data("invalid".utf8).write(to: corrupt)
        XCTAssertThrowsError(try WeChatStatement.decode(corrupt))
        let rows = try await store.search(LedgerQuery())
        XCTAssertTrue(rows.isEmpty)
    }
}

extension WeChatStatementTests {
    @MainActor
    func testPreviewFromFilePickerThenConfirm() async throws {
        let url = try workbook(rows: row(19, id: "A") + row(20, id: "B", direction: 14), count: 2)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let home = LedgerHome()
        window.rootViewController = home
        window.isHidden = false
        defer { window.isHidden = true }
        let done = expectation(description: "确认导入")
        let menu = LedgerFiles(store: store) { date, message in
            XCTAssertNotNil(date)
            XCTAssertTrue(message.contains("已导入 2 笔"))
            done.fulfill()
        }
        menu.open(in: home)
        func find(_ view: UIView) -> UIControl? {
            if view.accessibilityLabel == "导入数据" { return view as? UIControl }
            for child in view.subviews {
                if let control = find(child) { return control }
            }
            return nil
        }
        let open = try XCTUnwrap(find(menu.view))
        open.sendActions(for: .touchUpInside)
        for _ in 0..<200 where home.presentedViewController?.viewIfLoaded?.window == nil || home.presentedViewController?.isBeingPresented == true {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        let picker = try XCTUnwrap(home.presentedViewController as? UIDocumentPickerViewController)
        menu.documentPicker(picker, didPickDocumentsAt: [url])
        for _ in 0..<300 where !(home.presentedViewController is UINavigationController) || home.presentedViewController?.isBeingPresented == true {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        let navigation = try XCTUnwrap(home.presentedViewController as? UINavigationController)
        let preview = try XCTUnwrap(navigation.topViewController as? CSVPreview)
        XCTAssertEqual(preview.title, "微信支付账单")
        XCTAssertEqual(preview.tableView.numberOfRows(inSection: 0), 2)
        let before = try await store.search(LedgerQuery())
        XCTAssertTrue(before.isEmpty)
        let header = try XCTUnwrap(preview.tableView.tableHeaderView)
        XCTAssertGreaterThan(header.bounds.height, 120)
        let confirm = try XCTUnwrap(preview.navigationItem.rightBarButtonItem)
        UIApplication.shared.sendAction(try XCTUnwrap(confirm.action), to: confirm.target, from: confirm, for: nil)
        await fulfillment(of: [done], timeout: 8)
        let after = try await store.search(LedgerQuery())
        XCTAssertEqual(after.count, 2)
    }
}
