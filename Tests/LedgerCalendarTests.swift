import XCTest
import UIKit
@testable import SimpleBookkeeping

final class LedgerCalendarTests: XCTestCase {
    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
        Calendar.ledger.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    func testLocalLeapMonthKeepsDaysAndSeparatesDirections() {
        let last = date(2024, 2, 29, 23)
        let entries = [
            LedgerEntry(cents: 1245, date: last),
            LedgerEntry(direction: .income, cents: 701, date: last),
            LedgerEntry(cents: 1, date: date(2024, 2, 1)),
            LedgerEntry(cents: 900, date: date(2024, 1, 31, 23)),
            LedgerEntry(cents: 800, date: date(2024, 3, 1))
        ]
        let month = LedgerCalendar(month: last, entries: entries)
        XCTAssertEqual(month.leadingSpaces, 3)
        XCTAssertEqual(month.days.count, 29)
        XCTAssertEqual(month.weeks, 5)
        XCTAssertEqual(month.totals.expense, 1246)
        XCTAssertEqual(month.totals.income, 701)
        XCTAssertEqual(month.days[28].totals.balance, -544)
        XCTAssertEqual(month.days[28].entries.map(\.id), entries.prefix(2).map(\.id))
        XCTAssertTrue(month.days[1].entries.isEmpty)
        XCTAssertEqual(month.selection(preferred: nil, today: date(2024, 3, 1)), 28)
        XCTAssertEqual(month.selection(preferred: nil, today: date(2024, 2, 2)), 1)
        XCTAssertEqual(month.selection(preferred: last, today: date(2024, 2, 2)), 28)
    }

    func testFourAndSixWeekLayoutsAndEmptySelection() {
        let feb = LedgerCalendar(month: date(2021, 2, 11), entries: [])
        XCTAssertEqual(feb.leadingSpaces, 0)
        XCTAssertEqual(feb.weeks, 4)
        XCTAssertEqual(feb.selection(preferred: nil, today: date(2021, 3, 1)), 0)
        let aug = LedgerCalendar(month: date(2021, 8, 31), entries: [])
        XCTAssertEqual(aug.leadingSpaces, 6)
        XCTAssertEqual(aug.weeks, 6)
        XCTAssertEqual(aug.days.last?.date, date(2021, 8, 31))
    }

    func testCalendarAmountsKeepCentsBelowTenThousand() {
        XCTAssertEqual(LedgerCalendar.amount(0), "")
        XCTAssertEqual(LedgerCalendar.amount(1), "0.01")
        XCTAssertEqual(LedgerCalendar.amount(2100), "21")
        XCTAssertEqual(LedgerCalendar.amount(999999), "9999.99")
        XCTAssertEqual(LedgerCalendar.amount(1234567), "1.2万")
        XCTAssertEqual(LedgerCalendar.amount(10000000000), "1亿")
    }

    @MainActor
    func testSelectEmptyDayAndSaveTwiceThenCancelSwipeDeletion() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LedgerStore(file: folder.appendingPathComponent("ledger.db"))
        let month = date(2024, 2, 1)
        _ = try await store.save(LedgerEntry(cents: 300, date: month))
        var changes = 0
        let screen = LedgerCalendarController(month: month, store: store) { changes += 1 }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UINavigationController(rootViewController: screen)
        window.isHidden = false
        defer { window.isHidden = true }
        func find(_ name: String, in view: UIView) -> UIView? {
            if view.accessibilityIdentifier == name { return view }
            for child in view.subviews {
                if let found = find(name, in: child) { return found }
            }
            return nil
        }
        func waitUntil(_ condition: () -> Bool) async throws {
            for _ in 0..<200 {
                if condition() { return }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            XCTFail("等待日历更新超时")
        }
        let table = try XCTUnwrap(screen.tableView)
        try await waitUntil { table.numberOfRows(inSection: 0) == 1 }
        let leap = try XCTUnwrap(find("calendarDay.29", in: table) as? UIControl)
        leap.sendActions(for: .touchUpInside)
        XCTAssertEqual(table.numberOfRows(inSection: 0), 0)
        let add = try XCTUnwrap(find("calendarAdd", in: table) as? UIButton)
        add.sendActions(for: .touchUpInside)
        let nav = try XCTUnwrap(screen.presentedViewController as? UINavigationController)
        let editor = try XCTUnwrap(nav.topViewController as? EntryEditor)
        try await waitUntil { nav.view.window != nil && nav.transitionCoordinator == nil }
        let amount = try XCTUnwrap(find("entryAmount", in: editor.view) as? UITextField)
        let next = try XCTUnwrap(find("saveAndContinue", in: editor.view) as? UIButton)
        let save = try XCTUnwrap(find("saveEntry", in: editor.view) as? UIButton)
        amount.text = "12.50"
        next.sendActions(for: .touchUpInside)
        try await waitUntil { amount.text == "" }
        amount.text = "0.01"
        save.sendActions(for: .touchUpInside)
        try await waitUntil { screen.presentedViewController == nil && table.numberOfRows(inSection: 0) == 2 }
        let rows = try await store.entries(in: month)
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.filter { Calendar.ledger.isDate($0.date, inSameDayAs: date(2024, 2, 29)) }.count, 2)
        XCTAssertEqual(changes, 1)
        let config = try XCTUnwrap(screen.tableView(table, trailingSwipeActionsConfigurationForRowAt: IndexPath(row: 0, section: 0)))
        XCTAssertFalse(config.performsFirstActionWithFullSwipe)
        XCTAssertEqual(config.actions.map(\.title), ["删除", "再记一笔"])
        let delete = try XCTUnwrap(config.actions.first)
        delete.handler(delete, table) { XCTAssertFalse($0) }
        let alert = try XCTUnwrap(screen.presentedViewController as? UIAlertController)
        XCTAssertTrue(alert.message?.contains(rows[0].signedAmount) == true)
        XCTAssertEqual(alert.actions.map(\.style), [.cancel, .destructive])
        try await waitUntil { !alert.isBeingPresented }
        alert.dismiss(animated: false)
        let remaining = try await store.entries(in: month)
        XCTAssertEqual(remaining, rows)
        XCTAssertEqual(changes, 1)
    }
}
