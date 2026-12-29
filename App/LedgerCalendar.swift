import SnapKit
import UIKit

/// One local month, including days with no transactions. Columns start on Monday.
struct LedgerCalendar {
    let days: [LedgerDay]
    let leadingSpaces: Int
    let totals: LedgerTotals
    var weeks: Int { (leadingSpaces + days.count + 6) / 7 }

    init(month: Date, entries: [LedgerEntry], calendar: Calendar = .ledger) {
        let start = calendar.dateInterval(of: .month, for: month)?.start ?? calendar.startOfDay(for: month)
        leadingSpaces = (calendar.component(.weekday, from: start) + 5) % 7
        let records = entries.filter { calendar.isDate($0.date, equalTo: start, toGranularity: .month) }
        totals = LedgerTotals(records)
        let groups = Dictionary(grouping: records) { calendar.startOfDay(for: $0.date) }
        let range = calendar.range(of: .day, in: .month, for: start) ?? 1..<2
        days = range.map { number in
            let value = calendar.date(byAdding: .day, value: number - 1, to: start) ?? start
            let date = calendar.startOfDay(for: value)
            return LedgerDay(date: date, entries: groups[date] ?? [])
        }
    }

    func selection(preferred: Date?, today: Date = Date(), calendar: Calendar = .ledger) -> Int {
        for date in [preferred, today].compactMap({ $0 }) {
            if let index = days.firstIndex(where: { calendar.isDate($0.date, inSameDayAs: date) }) {
                return index
            }
        }
        return days.lastIndex(where: { !$0.entries.isEmpty }) ?? 0
    }

    static func amount(_ cents: Int64) -> String {
        if cents == 0 { return "" }
        if cents >= 1_000_000 {
            let unit: Int64 = cents >= 10_000_000_000 ? 10_000_000_000 : 1_000_000
            let tenths = cents / (unit / 10)
            let fraction = tenths % 10 == 0 ? "" : ".\(tenths % 10)"
            return "\(tenths / 10)\(fraction)" + (unit == 1_000_000 ? "万" : "亿")
        }
        return cents % 100 == 0 ? "\(cents / 100)" : Money.string(cents, grouped: false)
    }
}

final class LedgerCalendarController: UITableViewController {
    private let store: LedgerStore
    private let onChange: () -> Void
    private var month: Date
    private var model: LedgerCalendar?
    private var selected = 0
    private var task: Task<Void, Never>?
    private let selector = UIButton(type: .system)
    private let monthTotals = TotalsView()
    private let grid = UIStackView([])
    private let dayTitle = UILabel("", size: 17, weight: .bold)
    private let dayTotals = TotalsView()
    private let add = UIButton(type: .system)
    private let panel = UIView()
    private var day: LedgerDay? { model?.days[selected] }

    init(month: Date, store: LedgerStore = .shared, onChange: @escaping () -> Void) {
        self.month = month
        self.store = store
        self.onChange = onChange
        super.init(style: .plain)
    }
    required init?(coder: NSCoder) { fatalError("Use init(month:store:onChange:)") }
    deinit { task?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "收支日历"
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(close))
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "今天", style: .plain, target: self, action: #selector(today))
        tableView.backgroundColor = .canvas
        tableView.separatorStyle = .none
        tableView.rowHeight = 66
        tableView.register(LedgerCell.self, forCellReuseIdentifier: "entry")
        tableView.accessibilityIdentifier = "calendarEntries"
        setupHeader()
        load(month)
        NotificationCenter.default.addObserver(self, selector: #selector(refresh),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    private func setupHeader() {
        selector.titleLabel?.font = .systemFont(ofSize: 18, weight: .bold)
        selector.accessibilityIdentifier = "calendarMonth"
        selector.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let chooser = PeriodChooser(selected: self.month) { [weak self] date in self?.load(date) }
            self.presentFullScreen(UINavigationController(rootViewController: chooser))
        }, for: .touchUpInside)
        let previous = UIButton.symbol("chevron.left", label: "上个月") { [weak self] in self?.shift(-1) }
        let next = UIButton.symbol("chevron.right", label: "下个月") { [weak self] in self?.shift(1) }
        let toolbar = UIStackView([previous, selector, next], axis: .horizontal)
        let weekdays = UIStackView(["一", "二", "三", "四", "五", "六", "日"].map {
            let label = UILabel($0, size: 13, weight: .medium, color: .secondaryLabel)
            label.textAlignment = .center
            return label
        }, axis: .horizontal)
        weekdays.distribution = .fillEqually
        weekdays.snp.makeConstraints { $0.height.equalTo(28) }
        monthTotals.distribution = .fillEqually
        dayTotals.distribution = .fillEqually
        grid.distribution = .fillEqually
        grid.accessibilityIdentifier = "calendarGrid"
        let card = UIView()
        card.backgroundColor = .paper
        card.layer.cornerRadius = 20
        let body = UIStackView([toolbar, monthTotals, weekdays, grid], spacing: 4)
        card.addSubview(body)
        body.snp.makeConstraints { $0.horizontalEdges.equalToSuperview().inset(6); $0.verticalEdges.equalToSuperview().inset(8) }
        monthTotals.snp.makeConstraints { $0.height.equalTo(24) }
        monthTotals.isLayoutMarginsRelativeArrangement = true
        monthTotals.directionalLayoutMargins = .init(top: 0, leading: 14, bottom: 0, trailing: 14)
        for direction in [UISwipeGestureRecognizer.Direction.left, .right] {
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(swiped(_:)))
            swipe.direction = direction
            card.addGestureRecognizer(swipe)
        }
        add.setTitle("＋ 记一笔", for: .normal)
        add.titleLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
        add.accessibilityIdentifier = "calendarAdd"
        add.addAction(UIAction { [weak self] _ in self?.addEntry() }, for: .touchUpInside)
        add.snp.makeConstraints { $0.height.equalTo(44) }
        dayTitle.accessibilityIdentifier = "calendarDayTitle"
        dayTitle.adjustsFontSizeToFitWidth = true
        let heading = UIStackView([dayTitle, UIView(), add], axis: .horizontal)
        let detail = UIStackView([heading, dayTotals])
        detail.isLayoutMarginsRelativeArrangement = true
        detail.directionalLayoutMargins = .init(top: 0, leading: 10, bottom: 0, trailing: 10)
        detail.snp.makeConstraints { $0.height.equalTo(66) }
        let stack = UIStackView([card, detail], spacing: 8)
        panel.addSubview(stack)
        stack.snp.makeConstraints {
            $0.centerX.equalToSuperview()
            $0.width.equalToSuperview().offset(-20).priority(999)
            $0.width.lessThanOrEqualTo(640)
            $0.top.equalToSuperview().offset(6)
            $0.bottom.equalToSuperview().inset(10)
        }
    }

    @objc private func close() { dismiss(animated: true) }
    @objc private func today() { let now = Date(); load(now, preferred: now) }
    @objc private func refresh() { load(month, preferred: day?.date) }
    @objc private func swiped(_ gesture: UISwipeGestureRecognizer) { shift(gesture.direction == .left ? 1 : -1) }

    private func shift(_ delta: Int) {
        if let date = Calendar.ledger.date(byAdding: .month, value: delta, to: month) { load(date) }
    }

    private func load(_ date: Date, preferred: Date? = nil) {
        task?.cancel()
        task = Task { [weak self, store] in
            do {
                let entries = try await store.entries(in: date)
                guard let self, !Task.isCancelled else { return }
                let model = LedgerCalendar(month: date, entries: entries)
                self.month = date
                self.model = model
                selected = model.selection(preferred: preferred)
                let cal = Calendar.ledger
                selector.setTitle("\(cal.component(.year, from: date)) 年 \(cal.component(.month, from: date)) 月  ⌄", for: .normal)
                monthTotals.update(model.totals)
                panel.frame.size = CGSize(width: tableView.bounds.width, height: 214 + CGFloat(model.weeks) * 60)
                tableView.tableHeaderView = panel
                select(selected, reset: true)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.showError(error)
            }
        }
    }

    private func buildGrid(_ model: LedgerCalendar) {
        grid.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for week in 0..<model.weeks {
            let row = UIStackView([], axis: .horizontal)
            row.distribution = .fillEqually
            for column in 0..<7 {
                let i = week * 7 + column - model.leadingSpaces
                guard model.days.indices.contains(i) else { row.addArrangedSubview(UIView()); continue }
                let button = CalendarDayButton(day: model.days[i], selected: i == selected)
                button.addAction(UIAction { [weak self] _ in self?.select(i) }, for: .touchUpInside)
                row.addArrangedSubview(button)
            }
            grid.addArrangedSubview(row)
        }
    }

    private func select(_ index: Int, reset: Bool = false) {
        guard let model else { return }
        selected = index
        let chosen = model.days[index]
        if reset {
            buildGrid(model)
        } else {
            for case let row as UIStackView in grid.arrangedSubviews {
                for case let button as CalendarDayButton in row.arrangedSubviews {
                    button.isSelected = button.date == chosen.date
                }
            }
        }
        let title = chosen.date.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).month().day().weekday())
        dayTitle.text = "\(title)  ·  \(chosen.entries.count) 笔"
        dayTotals.update(chosen.totals)
        if chosen.entries.isEmpty {
            let empty = UILabel("当天还没有账单", size: 15, color: .secondaryLabel)
            empty.textAlignment = .center
            empty.frame.size.height = 68
            tableView.tableFooterView = empty
        } else { tableView.tableFooterView = nil }
        tableView.reloadLedger(resetPosition: reset)
        if !reset {
            let bottom = min(tableView.contentSize.height, panel.frame.height + 66)
            tableView.scrollRectToVisible(CGRect(x: 0, y: bottom - 1, width: 1, height: 1), animated: true)
        }
    }

    private func addEntry() {
        guard let day else { return }
        let calendar = Calendar.ledger
        let now = Date()
        let date = calendar.date(bySettingHour: calendar.component(.hour, from: now),
                                 minute: calendar.component(.minute, from: now), second: 0, of: day.date) ?? day.date
        edit(LedgerEntry(date: date), existing: false)
    }

    private func edit(_ entry: LedgerEntry, existing: Bool) {
        let editor = EntryEditor(entry: entry, editing: existing, store: store, dateChosen: true, onCancel: { [weak self] in
            self?.dismiss(animated: true)
        }, onSaved: { [weak self] saved in
            self?.dismiss(animated: true)
            self?.changed(saved.date)
        }, onDeleted: existing ? { [weak self] in
            self?.dismiss(animated: true)
            self?.changed(entry.date)
        } : nil)
        presentFullScreen(UINavigationController(rootViewController: editor))
    }

    private func changed(_ date: Date) {
        load(date, preferred: date)
        onChange()
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { day?.entries.count ?? 0 }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "entry", for: indexPath) as! LedgerCell
        if let entries = day?.entries { cell.update(entries[indexPath.row], first: indexPath.row == 0, last: indexPath.row == entries.count - 1) }
        return cell
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        if let entry = day?.entries[indexPath.row] { edit(entry, existing: true) }
    }
    override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt path: IndexPath) -> UISwipeActionsConfiguration? {
        guard let entry = day?.entries[path.row] else { return nil }
        return ledgerActions(for: entry, store: store, onDeleted: { [weak self] in
            self?.changed(entry.date)
        }) { [weak self] in self?.changed($0.date) }
    }
}

private final class CalendarDayButton: UIControl {
    let date: Date
    private let numberLabel = UILabel("", size: 16, weight: .semibold)
    private let expense = UILabel("", size: 11, weight: .medium)
    private let income = UILabel("", size: 11, weight: .semibold)
    override var isSelected: Bool {
        didSet {
            numberLabel.textColor = isSelected ? .white : .ink
            expense.textColor = isSelected ? .white : .ink
            income.textColor = isSelected ? .apricot : .action
            backgroundColor = isSelected ? .pine : (Calendar.ledger.isDateInToday(date) ? UIColor.action.withAlphaComponent(0.10) : .clear)
            accessibilityTraits = isSelected ? [.button, .selected] : .button
        }
    }

    init(day: LedgerDay, selected: Bool) {
        date = day.date
        super.init(frame: .zero)
        let today = Calendar.ledger.isDateInToday(day.date)
        let number = Calendar.ledger.component(.day, from: day.date)
        numberLabel.text = today ? "今" : String(number)
        let sums = day.totals
        expense.text = LedgerCalendar.amount(sums.expense)
        income.text = LedgerCalendar.amount(sums.income)
        if sums.income > 0 { income.text = "+" + (income.text ?? "") }
        for label in [numberLabel, expense, income] {
            label.textAlignment = .center
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.65
        }
        let labels = UIStackView([numberLabel, expense, income], spacing: 1)
        labels.isUserInteractionEnabled = false
        addSubview(labels)
        labels.snp.makeConstraints { $0.centerY.equalToSuperview(); $0.horizontalEdges.equalToSuperview().inset(1) }
        for label in [expense, income] { label.snp.makeConstraints { $0.height.equalTo(14) } }
        layer.cornerRadius = 12
        isSelected = selected
        isAccessibilityElement = true
        accessibilityIdentifier = "calendarDay.\(number)"
        accessibilityLabel = (today ? "今天，" : "") + day.date.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).month().day())
        accessibilityValue = "\(day.entries.count) 笔，支出 \(Money.string(sums.expense)) 元，收入 \(Money.string(sums.income)) 元"
    }
    required init?(coder: NSCoder) { fatalError("Use init(day:selected:)") }
}
