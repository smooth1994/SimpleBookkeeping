import UIKit
import XCTest
@testable import SimpleBookkeeping

final class ManualEntryTests: XCTestCase {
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

    func testShortcutsAreBoundedAndIndependentByDirection() async throws {
        let defaults = try await store.categoryShortcuts(for: .expense)
        XCTAssertEqual(defaults, [.dining, .transit, .shopping, .daily])
        let categories: [SimpleBookkeeping.Category] = [.other, .leisure, .health, .education, .health]
            + Array(repeating: .other, count: 55) + Array(repeating: .shopping, count: 5)
        var rows = categories.enumerated().map { index, category in
            LedgerEntry(cents: 100, category: category, date: Date(timeIntervalSince1970: Double(500 - index)))
        }
        rows.append(LedgerEntry(direction: .income, cents: 200, category: .refund))
        _ = try await store.saveBatch(rows)
        let expense = try await store.categoryShortcuts(for: .expense)
        let income = try await store.categoryShortcuts(for: .income)
        XCTAssertEqual(expense, [.health, .leisure, .education, .dining])
        XCTAssertEqual(income, [.refund, .salary, .transfer, .redPacket])
    }

    @MainActor
    private func control<T: UIView>(_ view: UIView, _ identifier: String) throws -> T {
        func find(_ node: UIView) -> T? {
            if node.accessibilityIdentifier == identifier { return node as? T }
            for child in node.subviews {
                if let found = find(child) { return found }
            }
            return nil
        }
        return try XCTUnwrap(find(view), identifier)
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<150 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("等待界面更新超时")
    }

    @MainActor
    private func tapLeftButton(_ editor: EntryEditor) throws {
        let item = try XCTUnwrap(editor.navigationItem.leftBarButtonItem)
        UIApplication.shared.sendAction(try XCTUnwrap(item.action), to: item.target, from: item, for: nil)
    }

    @MainActor
    func testContinueCommitsOnceAndResetsOnlyTransactionFields() async throws {
        var completed: LedgerEntry?
        let editor = EntryEditor(entry: LedgerEntry(), store: store, onCancel: { XCTFail() }, onSaved: { completed = $0 })
        let amount: UITextField = try control(editor.view, "entryAmount")
        let merchant: UITextField = try control(editor.view, "entryMerchant")
        let note: UITextField = try control(editor.view, "entryNote")
        let direction: UISegmentedControl = try control(editor.view, "entryDirection")
        let date: UIDatePicker = try control(editor.view, "entryDate")
        let yesterday: UIButton = try control(editor.view, "quickDate")
        let next: UIButton = try control(editor.view, "saveAndContinue")
        let save: UIButton = try control(editor.view, "saveEntry")
        yesterday.sendActions(for: .touchUpInside)
        XCTAssertTrue(Calendar.ledger.isDateInYesterday(date.date))
        let chosen = date.date
        direction.selectedSegmentIndex = 1
        direction.sendActions(for: .valueChanged)
        let category: UIButton = try control(editor.view, "quickCategory.转账")
        category.sendActions(for: .touchUpInside)
        amount.text = "31.20"
        merchant.text = "公司工资"
        merchant.sendActions(for: .editingChanged)
        note.text = "补记"
        next.sendActions(for: .touchUpInside)
        next.sendActions(for: .touchUpInside)
        try await waitUntil { amount.text == "" }
        XCTAssertNil(completed)
        XCTAssertEqual(merchant.text, "")
        XCTAssertEqual(note.text, "")
        XCTAssertEqual(direction.selectedSegmentIndex, 1)
        XCTAssertEqual(date.date, chosen)
        let rows = try await store.search(LedgerQuery())
        XCTAssertEqual(rows.map(\.category), [.transfer])
        XCTAssertEqual(rows.first?.cents, 3120)
        XCTAssertEqual(rows.first?.note, "补记")
        XCTAssertEqual(rows.first?.date, chosen)
        yesterday.sendActions(for: .touchUpInside)
        XCTAssertTrue(Calendar.ledger.isDateInToday(date.date))
        amount.text = "6"
        merchant.text = "退款"
        merchant.sendActions(for: .editingChanged)
        save.sendActions(for: .touchUpInside)
        try await waitUntil { completed != nil }
        let all = try await store.search(LedgerQuery())
        XCTAssertEqual(all.map(\.category), [.refund, .transfer])
        XCTAssertEqual(Set(all.map(\.id)).count, 2)
        XCTAssertEqual(completed?.id, all.first?.id)
        XCTAssertEqual(LedgerTotals(all).income, 3720)
    }

    @MainActor
    func testFinishOnEmptyNextDraftReturnsLastSavedRecord() async throws {
        var completed: LedgerEntry?
        let editor = EntryEditor(entry: LedgerEntry(), store: store, onCancel: { XCTFail() }, onSaved: { completed = $0 })
        let amount: UITextField = try control(editor.view, "entryAmount")
        amount.text = "0.01"
        let next: UIButton = try control(editor.view, "saveAndContinue")
        next.sendActions(for: .touchUpInside)
        try await waitUntil { editor.navigationItem.leftBarButtonItem?.title == "完成" }
        try tapLeftButton(editor)
        let rows = try await store.search(LedgerQuery())
        XCTAssertEqual(rows.map(\.cents), [1])
        XCTAssertEqual(completed?.id, rows.first?.id)
    }

    @MainActor
    func testRepeatFromSearchRequiresSaveAndLeavesReceiptIntact() async throws {
        let source = LedgerEntry(direction: .income, cents: 3280, merchant: "小林", category: .transfer,
                                 date: Date(timeIntervalSince1970: 100), note: "车费", fingerprint: "source:1")
        _ = try await store.save(source)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        var saved = false
        let screen = LedgerSearch(month: source.date, store: store) { saved = true }
        window.rootViewController = UINavigationController(rootViewController: screen)
        window.isHidden = false
        defer { window.isHidden = true }
        let table: UITableView = try control(screen.view, "searchResults")
        try await waitUntil { table.numberOfSections == 1 }
        let config = try XCTUnwrap(screen.tableView(table, trailingSwipeActionsConfigurationForRowAt: IndexPath(row: 0, section: 0)))
        XCTAssertFalse(config.performsFirstActionWithFullSwipe)
        let action = try XCTUnwrap(config.actions.first)
        let start = Date()
        action.handler(action, table) { XCTAssertTrue($0) }
        let nav = try XCTUnwrap(screen.presentedViewController as? UINavigationController)
        let editor = try XCTUnwrap(nav.topViewController as? EntryEditor)
        try await waitUntil { nav.view.window != nil && nav.transitionCoordinator == nil }
        let before = try await store.search(LedgerQuery())
        XCTAssertEqual(before.count, 1)
        let amount: UITextField = try control(editor.view, "entryAmount")
        XCTAssertEqual(amount.text, "32.80")
        amount.text = "8.8"
        let save: UIButton = try control(editor.view, "saveEntry")
        save.sendActions(for: .touchUpInside)
        try await waitUntil { saved && screen.presentedViewController == nil }
        let rows = try await store.search(LedgerQuery())
        XCTAssertEqual(rows.count, 2)
        let copy = try XCTUnwrap(rows.first)
        XCTAssertNotEqual(source.id, copy.id)
        XCTAssertNil(copy.fingerprint)
        XCTAssertGreaterThanOrEqual(copy.date, start)
        XCTAssertGreaterThanOrEqual(copy.createdAt, start)
        XCTAssertEqual(copy.cents, 880)
        XCTAssertEqual(copy.merchant, source.merchant)
        XCTAssertEqual(copy.note, source.note)
        XCTAssertEqual(copy.direction, source.direction)
        XCTAssertEqual(copy.category, source.category)
        let original = try await store.existing(fingerprint: "source:1")
        XCTAssertEqual(original, before.first)
    }
}

extension ManualEntryTests {
    @MainActor
    func testMonthReturnAndManualKeyboardLayout() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = try XCTUnwrap(scene.windows.first { $0.rootViewController is LedgerHome })
        let home = try XCTUnwrap(window.rootViewController as? LedgerHome)
        defer { home.dismiss(animated: false) }
        let today: UIButton = try control(home.view, "returnToCurrentMonth")
        let card = try XCTUnwrap(today.superview as? SummaryCard)
        card.onShift?(-1)
        try await waitUntil { !today.isHidden }
        window.layoutIfNeeded()
        let center = today.convert(CGPoint(x: today.bounds.midX, y: today.bounds.midY), to: window)
        XCTAssertTrue(window.hitTest(center, with: nil) === today)
        today.sendActions(for: .touchUpInside)
        try await waitUntil { today.isHidden }
        let manual: UIButton = try control(home.view, "manualEntry")
        manual.sendActions(for: .touchUpInside)
        let nav = try XCTUnwrap(home.presentedViewController as? UINavigationController)
        let editor = try XCTUnwrap(nav.topViewController as? EntryEditor)
        let amount: UITextField = try control(editor.view, "entryAmount")
        try await waitUntil { amount.isFirstResponder && nav.transitionCoordinator == nil }
        let save: UIButton = try control(editor.view, "saveEntry")
        let next: UIButton = try control(editor.view, "saveAndContinue")
        window.layoutIfNeeded()
        for button in [save, next] {
            let frame = button.convert(button.bounds, to: editor.view)
            XCTAssertTrue(editor.view.safeAreaLayoutGuide.layoutFrame.contains(frame))
            XCTAssertLessThanOrEqual(frame.maxY, editor.view.keyboardLayoutGuide.layoutFrame.minY)
            XCTAssertGreaterThanOrEqual(frame.height, 44)
        }
        try tapLeftButton(editor)
        try await waitUntil { home.presentedViewController == nil }
    }

    @MainActor
    func testCancelWithChangesAndInvalidAmountNeverWrite() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let editor = EntryEditor(entry: LedgerEntry(), store: store, onCancel: { XCTFail() }, onSaved: { _ in XCTFail() })
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.isHidden = false
        defer { window.isHidden = true }
        let amount: UITextField = try control(editor.view, "entryAmount")
        try await waitUntil { editor.view.window != nil && editor.isViewLoaded && editor.transitionCoordinator == nil }
        amount.text = "0.001"
        let save: UIButton = try control(editor.view, "saveEntry")
        save.sendActions(for: .touchUpInside)
        try await waitUntil { editor.presentedViewController?.isBeingPresented == false }
        XCTAssertTrue(editor.presentedViewController is UIAlertController)
        editor.dismiss(animated: false)
        try await waitUntil { editor.presentedViewController == nil }
        XCTAssertEqual(amount.text, "0.001")
        try tapLeftButton(editor)
        let prompt = try XCTUnwrap(editor.presentedViewController as? UIAlertController)
        XCTAssertEqual(prompt.actions.map(\.style), [.cancel, .destructive])
        let rows = try await store.search(LedgerQuery())
        XCTAssertTrue(rows.isEmpty)
    }
}

extension ManualEntryTests {
    func testAmountShorthandIsLimitedToUserInput() {
        XCTAssertEqual(Money.inputCents(".5"), 50)
        XCTAssertEqual(Money.inputCents("12."), 1200)
        XCTAssertEqual(Money.inputCents(" ￥１，２３４．５６ 元 "), 123456)
        for invalid in ["¥", "元", "0.", ".", "0.001", "¥-23", "15 16", "USD 15", "1,2", "10元元"] {
            XCTAssertNil(Money.inputCents(invalid), invalid)
        }
        XCTAssertNil(Money.cents(".5"))
        XCTAssertNil(Money.cents("12."))
        XCTAssertNil(Money.cents("￥１，２３４．５６ 元"))
    }

    @MainActor
    func testSearchRefreshKeepsPositionButChangingQueryStartsAtTop() async throws {
        let rows = (1...80).map { LedgerEntry(cents: Int64($0), merchant: "通勤", category: .transit) }
        _ = try await store.saveBatch(rows)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let screen = LedgerSearch(month: Date(), store: store) {}
        window.rootViewController = UINavigationController(rootViewController: screen)
        window.isHidden = false
        defer { window.isHidden = true }
        let table: UITableView = try control(screen.view, "searchResults")
        try await waitUntil { table.window != nil && table.numberOfSections == 1 && !table.visibleCells.isEmpty }
        window.layoutIfNeeded()
        table.setContentOffset(CGPoint(x: 0, y: 1180), animated: false)
        table.layoutIfNeeded()
        XCTAssertEqual(table.contentOffset.y, 1180, accuracy: 2)
        var changed = rows[0]
        changed.merchant = "地铁"
        _ = try await store.save(changed, editing: true)
        try await store.delete(rows[1].id)
        screen.refresh()
        try await waitUntil { table.numberOfRows(inSection: 0) == 79 }
        window.layoutIfNeeded()
        XCTAssertEqual(table.contentOffset.y, 1180, accuracy: 2)
        let field: UISearchTextField = try control(screen.view, "ledgerQuery")
        field.text = "通勤"
        field.sendActions(for: .editingChanged)
        try await waitUntil { table.numberOfRows(inSection: 0) == 78 }
        XCTAssertEqual(table.contentOffset.y, 0, accuracy: 1)
    }
}
