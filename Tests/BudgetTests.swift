import UIKit
import XCTest
@testable import SimpleBookkeeping

final class BudgetTests: XCTestCase {
    private var folder: URL!
    private var store: LedgerStore!
    private var file: URL { folder.appendingPathComponent("ledger.db") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = LedgerStore(file: file)
    }

    override func tearDownWithError() throws {
        store = nil
        try FileManager.default.removeItem(at: folder)
    }

    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        Calendar.ledger.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    func testAmountValidationAndAllocation() {
        XCTAssertNil(MonthlyBudget(total: 0))
        XCTAssertNil(MonthlyBudget(total: 100_000_000_000))
        XCTAssertNil(MonthlyBudget(total: 80, limits: [.dining: -1]))
        XCTAssertNil(MonthlyBudget(total: 80, limits: [.dining: 0]))
        XCTAssertNil(MonthlyBudget(total: 80, limits: [.dining: 50, .daily: 31]))
        XCTAssertNotNil(MonthlyBudget(total: 80, limits: [.dining: 50, .daily: 30]))
        XCTAssertNotNil(MonthlyBudget(total: 1))
        XCTAssertNotNil(MonthlyBudget(total: 99_999_999_999))
    }

    func testRoundTripAcrossYearsEditingAndRemovalLeaveEntriesIntact() async throws {
        let dec = date(2025, 12, 31), jan = date(2026, 1, 1)
        let entry = LedgerEntry(cents: 200, category: .transit, date: dec, fingerprint: "transit")
        _ = try await store.save(entry)
        let before = try await store.entries(in: dec)
        let plan = try XCTUnwrap(MonthlyBudget(total: 10001, limits: [.transit: 9999, .other: 1]))
        try await store.setBudget(plan, for: dec)
        let second = LedgerStore(file: file)
        let same = try await second.budget(for: date(2025, 12, 1))
        let missing = try await second.budget(for: jan)
        XCTAssertEqual(same, plan)
        XCTAssertNil(missing)
        let replacement = try XCTUnwrap(MonthlyBudget(total: 1))
        try await second.setBudget(plan, for: jan)
        try await second.setBudget(replacement, for: dec)
        let edited = try await store.budget(for: dec)
        XCTAssertEqual(edited, replacement)
        try await store.setBudget(nil, for: dec)
        let removed = try await second.budget(for: dec)
        let kept = try await second.budget(for: jan)
        XCTAssertNil(removed)
        XCTAssertEqual(kept, plan)
        let after = try await second.entries(in: dec)
        XCTAssertEqual(before, after)
    }

    func testSpendingIncludesUncappedAndExcludesIncomeAndOtherMonths() async throws {
        let month = date(2026, 12, 10)
        let plan = try XCTUnwrap(MonthlyBudget(total: 10000, limits: [.dining: 3000, .daily: 2500]))
        try await store.setBudget(plan, for: month)
        let data = Data("日期,收支,金额,分类\n2026-12-01,支出,30.01,餐饮\n2026-12-31,支出,65,交通\n2026-12-15,收入,25,退款\n2027-01-01,支出,99,餐饮".utf8)
        let preview = try await LedgerCSV.preview(data, store: store)
        var entries = try await preview.save(to: store)
        let report = ExpenseReport(month: month, entries: entries)
        XCTAssertEqual(report.total, 9501)
        XCTAssertEqual(plan.usage(for: report, category: .dining)?.status, "超出 ¥0.01")
        XCTAssertEqual(plan.usage(for: report, category: .daily)?.remaining, 2500)
        XCTAssertNil(plan.usage(for: report, category: .transit))
        entries[0].category = .daily
        _ = try await store.save(entries[0], editing: true)
        try await store.delete(entries[1].id)
        let updated = ExpenseReport(month: month, entries: try await store.entries(in: month))
        XCTAssertEqual(updated.total, 3001)
        XCTAssertEqual(plan.usage(for: updated, category: .dining)?.remaining, 3000)
        XCTAssertEqual(plan.usage(for: updated, category: .daily)?.remaining, -501)
        let kept = try await store.budget(for: month)
        XCTAssertEqual(kept, plan)
    }

    func testDailyAllowanceLeapMonthFuturePastAndLastDay() throws {
        let month = date(2024, 2, 2)
        let usage = BudgetUsage(limit: 1001, spent: 1)
        let future = try XCTUnwrap(usage.dailyAllowance(month: month, today: date(2024, 1, 31)))
        XCTAssertEqual(future.days, 29)
        XCTAssertEqual(future.cents, 34)
        XCTAssertEqual(usage.dailyAllowance(month: month, today: date(2024, 2, 27))?.cents, 333)
        XCTAssertEqual(usage.dailyAllowance(month: month, today: date(2024, 2, 29))?.cents, 1000)
        XCTAssertNil(usage.dailyAllowance(month: month, today: date(2024, 3, 1)))
        XCTAssertEqual(BudgetUsage(limit: 1, spent: 2).dailyAllowance(month: month, today: month)?.cents, 0)
    }

    func testProgressDistinguishesLastCentFromOverrun() {
        for (amount, text) in [(0, "0%"), (1, "<1%"), (290, "29%"), (999, "99%"), (1000, "100%"),
                               (1001, ">100%"), (2500, "250%")] {
            let usage = BudgetUsage(limit: 1000, spent: Int64(amount))
            XCTAssertEqual(usage.percentage, text)
            XCTAssertEqual(usage.progress, min(1, Float(amount) / 1000))
        }
        XCTAssertEqual(BudgetUsage(limit: 100, spent: 100).status, "已用完")
    }

    @MainActor
    private func find(_ root: UIView, _ id: String) -> UIView? {
        if root.accessibilityIdentifier == id { return root }
        for child in root.subviews {
            if let result = find(child, id) { return result }
        }
        return nil
    }

    @MainActor
    private func waitUntil(_ ready: () -> Bool) async throws {
        for _ in 0..<250 {
            if ready() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        throw ScreenTimeout.elapsed
    }

    private enum ScreenTimeout: Error { case elapsed }

    @MainActor
    private func enter(_ text: String, _ field: UITextField) {
        field.text = text
        field.sendActions(for: .editingChanged)
    }

    @MainActor
    func testDraftRejectsInvalidAllocationAndAllowsClearingCategory() async throws {
        let editor = BudgetEditor(month: Date(), plan: nil, copying: false, store: store) { XCTFail() }
        let total = try XCTUnwrap(find(editor.view, "budgetTotal") as? UITextField)
        let limit = try XCTUnwrap(find(editor.view, "limit.餐饮") as? UITextField)
        let save = try XCTUnwrap(editor.navigationItem.rightBarButtonItem)
        XCTAssertFalse(save.isEnabled)
        enter("￥１，０００．５０元", total)
        XCTAssertTrue(save.isEnabled)
        for invalid in ["1000.51", "0", "x", "0.001", "-5"] {
            enter(invalid, limit)
            XCTAssertFalse(save.isEnabled)
        }
        enter("", limit)
        XCTAssertTrue(save.isEnabled)
        let plan = try await store.budget(for: Date())
        XCTAssertNil(plan)
    }

    @MainActor
    func testCopyReviewSaveNavigateAndCorrectEntry() async throws {
        let month = date(2026, 1, 1)
        let prior = date(2025, 12, 31)
        let plan = try XCTUnwrap(MonthlyBudget(total: 250000, limits: [.dining: 25000, .shopping: 15000, .daily: 50000, .transit: 20000]))
        try await store.setBudget(plan, for: prior)
        _ = try await store.saveBatch([
            LedgerEntry(cents: 29850, category: .dining, date: month),
            LedgerEntry(cents: 12270, category: .shopping, date: month),
            LedgerEntry(cents: 25800, category: .daily, date: month),
            LedgerEntry(cents: 68000, category: .lodging, date: month)
        ])
        var changes = 0
        let screen = BudgetController(month: month, store: store) { changes += 1 }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let nav = UINavigationController(rootViewController: screen)
        window.rootViewController = nav
        window.tintColor = .action
        window.isHidden = false
        defer { window.isHidden = true }
        try await waitUntil { self.find(screen.view, "copyBudget") != nil }
        let copy = try XCTUnwrap(find(screen.view, "copyBudget") as? UIButton)
        copy.sendActions(for: .touchUpInside)
        let presented = try XCTUnwrap(screen.presentedViewController as? UINavigationController)
        let draft = try XCTUnwrap(presented.topViewController as? BudgetEditor)
        try await waitUntil { presented.view.window != nil && presented.transitionCoordinator == nil }
        let before = try await store.budget(for: month)
        XCTAssertNil(before)
        let total = try XCTUnwrap(find(draft.view, "budgetTotal") as? UITextField)
        XCTAssertEqual(total.text, "2500.00")
        enter("2800", total)
        capture(window, name: "editor")
        let save = try XCTUnwrap(draft.navigationItem.rightBarButtonItem)
        UIApplication.shared.sendAction(try XCTUnwrap(save.action), to: save.target, from: save, for: nil)
        try await waitUntil { self.find(screen.view, "budgetBalance") != nil }
        window.layoutIfNeeded()
        XCTAssertEqual(changes, 1)
        let copied = try await store.budget(for: month)
        XCTAssertEqual(copied?.limits, plan.limits)
        XCTAssertEqual(copied?.total, 280000)
        let unchanged = try await store.budget(for: prior)
        XCTAssertEqual(unchanged, plan)
        let row = try XCTUnwrap(find(screen.view, "budgetRow.餐饮") as? UIControl)
        XCTAssertTrue(row.accessibilityValue?.contains("超出 ¥48.50") == true)
        XCTAssertNotNil(find(screen.view, "budgetRow.住宿"))
        capture(window, name: "budget")
        row.sendActions(for: .touchUpInside)
        let detail = try XCTUnwrap(nav.topViewController as? ExpenseReportController)
        try await waitUntil { detail.view.window != nil && nav.transitionCoordinator == nil }
        XCTAssertEqual(detail.tableView.numberOfSections, 1)
        let path = IndexPath(row: 0, section: 0)
        detail.tableView(detail.tableView, didSelectRowAt: path)
        let editNav = try XCTUnwrap(detail.presentedViewController as? UINavigationController)
        let editor = try XCTUnwrap(editNav.topViewController as? EntryEditor)
        try await waitUntil { editNav.view.window != nil && editNav.transitionCoordinator == nil }
        let field = try XCTUnwrap(find(editor.view, "entryAmount") as? UITextField)
        enter("200", field)
        let update = try XCTUnwrap(editor.navigationItem.rightBarButtonItem)
        UIApplication.shared.sendAction(try XCTUnwrap(update.action), to: update.target, from: update, for: nil)
        try await waitUntil { changes == 2 && detail.presentedViewController == nil && self.find(screen.view, "budgetRow.餐饮") != nil }
        XCTAssertTrue(find(screen.view, "budgetRow.餐饮")?.accessibilityValue?.contains("剩余 ¥50.00") == true)
        let entries = try await store.entries(in: month)
        XCTAssertEqual(entries.first { $0.category == .dining }?.cents, 20000)
        nav.popViewController(animated: false)
        let next = try XCTUnwrap(find(screen.view, "budgetNext") as? UIButton)
        let previous = try XCTUnwrap(find(screen.view, "budgetPrevious") as? UIButton)
        next.sendActions(for: .touchUpInside)
        previous.sendActions(for: .touchUpInside)
        previous.sendActions(for: .touchUpInside)
        try await waitUntil { (self.find(screen.view, "budgetBalance") as? UILabel)?.text == "¥2,500.00" }
        XCTAssertNil(find(screen.view, "budgetRow.住宿"))
    }

    @MainActor
    func testHomeWarnsEvenWithMoneyLeftAndResetsOnMonthChange() throws {
        let plan = try XCTUnwrap(MonthlyBudget(total: 200000, limits: [.dining: 500, .daily: 100]))
        let entries = [LedgerEntry(cents: 300, category: .dining),
                       LedgerEntry(cents: 201, category: .dining),
                       LedgerEntry(direction: .income, cents: 200, category: .dining),
                       LedgerEntry(cents: 100, category: .daily),
                       LedgerEntry(cents: 60000, category: .shopping)]
        let count = plan.overLimitCount(in: entries)
        XCTAssertEqual(count, 1)
        let control = BudgetShortcut()
        control.frame = CGRect(x: 0, y: 0, width: 280, height: 56)
        control.update(plan: plan, spent: LedgerTotals(entries).expense, overLimitCount: count)
        control.layoutIfNeeded()
        XCTAssertEqual(control.accessibilityValue, "剩余 ¥1,393.99，1 类超支")
        XCTAssertTrue(control.hitTest(CGPoint(x: 140, y: 28), with: nil) === control)
        control.showUnavailable()
        XCTAssertEqual(control.accessibilityValue, "读取失败，点此重试")
        control.update(plan: nil, spent: 0, overLimitCount: 0)
        XCTAssertEqual(control.accessibilityValue, "去设置")
    }

    @MainActor
    func testHomeOpensSelectedBudgetMonth() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let home = LedgerHome()
        window.rootViewController = home
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        let today = try XCTUnwrap(find(home.view, "returnToCurrentMonth") as? UIButton)
        let card = try XCTUnwrap(today.superview as? SummaryCard)
        card.onShift?(-1)
        try await waitUntil { !today.isHidden }
        window.layoutIfNeeded()
        let shortcut = try XCTUnwrap(find(home.view, "monthlyBudget") as? BudgetShortcut)
        let center = shortcut.convert(CGPoint(x: shortcut.bounds.midX, y: shortcut.bounds.midY), to: window)
        XCTAssertTrue(window.hitTest(center, with: nil) === shortcut)
        shortcut.sendActions(for: .touchUpInside)
        let nav = try XCTUnwrap(home.presentedViewController as? UINavigationController)
        let screen = try XCTUnwrap(nav.topViewController as? BudgetController)
        try await waitUntil { nav.view.window != nil && nav.transitionCoordinator == nil }
        let selected = try XCTUnwrap(find(screen.view, "budgetMonth") as? UIButton)
        XCTAssertEqual(selected.currentTitle, Calendar.ledger.date(byAdding: .month, value: -1, to: Date())?.budgetMonth)
        home.dismiss(animated: false)
    }

    @MainActor
    func testDeleteRequiresConfirmationAndCancelPreservesPlan() async throws {
        let month = date(2024, 2, 15)
        let plan = try XCTUnwrap(MonthlyBudget(total: 1000, limits: [.dining: 100]))
        try await store.setBudget(plan, for: month)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let editor = BudgetEditor(month: month, plan: plan, copying: false, store: store) { XCTFail() }
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.isHidden = false
        defer { window.isHidden = true }
        let remove = try XCTUnwrap(find(editor.view, "removeBudget") as? UIButton)
        remove.sendActions(for: .touchUpInside)
        try await waitUntil { editor.presentedViewController?.isBeingPresented == false }
        let alert = try XCTUnwrap(editor.presentedViewController as? UIAlertController)
        XCTAssertEqual(alert.actions.map(\.style), [.cancel, .destructive])
        editor.dismiss(animated: false)
        try await waitUntil { editor.presentedViewController == nil }
        let saved = try await store.budget(for: month)
        XCTAssertEqual(saved, plan)
    }

    @MainActor
    private func capture(_ window: UIWindow, name: String) {
        window.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
