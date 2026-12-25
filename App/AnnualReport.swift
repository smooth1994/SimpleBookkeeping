import SnapKit
import UIKit

final class AnnualReportController: UITableViewController {
    private let store: LedgerStore
    private let onChange: () -> Void
    private var date: Date
    private let summary = SummaryCard(period: .year)
    private var sections: [AnnualReport.Section] = []
    private var loadTask: Task<Void, Never>?

    init(date: Date, store: LedgerStore, onChange: @escaping () -> Void = {}) {
        self.onChange = onChange
        self.date = date
        self.store = store
        super.init(style: .grouped)
    }
    required init?(coder: NSCoder) { fatalError("Use init(date:store:)") }
    deinit { loadTask?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "年度账单"
        navigationItem.backButtonTitle = "年度账单"
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(close))
        tableView.backgroundColor = .canvas
        tableView.separatorStyle = .none
        tableView.sectionHeaderTopPadding = 0
        tableView.sectionHeaderHeight = 58
        tableView.sectionFooterHeight = 0.01
        tableView.rowHeight = 76
        tableView.register(ReportGroupCell.self, forCellReuseIdentifier: "group")

        summary.onChoose = { [weak self] in
            guard let self else { return }
            let chooser = PeriodChooser(selected: self.date, period: .year) { [weak self] in self?.loadYear($0) }
            self.presentFullScreen(UINavigationController(rootViewController: chooser))
        }
        summary.onShift = { [weak self] offset in
            guard let self, let next = Calendar.ledger.date(byAdding: .year, value: offset, to: self.date) else { return }
            self.loadYear(next)
        }
        summary.onToday = { [weak self] in self?.loadYear(Date()) }

        let header = UIView()
        header.addSubview(summary)
        summary.snp.makeConstraints {
            $0.top.equalToSuperview().inset(12)
            $0.horizontalEdges.equalToSuperview().inset(20)
        }
        header.frame.size = CGSize(width: tableView.bounds.width, height: SummaryCard.height + 12)
        tableView.tableHeaderView = header
        loadYear(date)
    }

    @objc private func close() { dismiss(animated: true) }

    private func loadYear(_ date: Date) {
        loadTask?.cancel()
        self.date = date
        summary.update(date: date, totals: nil)
        sections = []
        tableView.tableFooterView = nil
        tableView.reloadData()
        tableView.setContentOffset(CGPoint(x: 0, y: -tableView.adjustedContentInset.top), animated: false)
        loadTask = Task { [weak self, store] in
            do {
                let report = try await store.annualReport(for: date)
                guard let self, !Task.isCancelled else { return }
                self.summary.update(date: date, totals: report.totals)
                self.sections = report.sections
                if report.sections.isEmpty {
                    let message = UILabel("这一年还没有账单", size: 16, color: .secondaryLabel)
                    message.textAlignment = .center
                    message.frame.size.height = 130
                    self.tableView.tableFooterView = message
                }
                self.tableView.reloadData()
            } catch {
                if !Task.isCancelled { self?.showError(error) }
            }
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        sections[section].groups.count
    }

    override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        let data = sections[section]
        let title = UILabel("分类" + data.direction.rawValue, size: 19, weight: .semibold)
        let detail = UILabel("\(data.groups.count) 类  ·  \(data.count) 笔", size: 14, color: .secondaryLabel)
        detail.textAlignment = .right
        let row = UIStackView([title, detail], axis: .horizontal, spacing: 8)
        let holder = UIView()
        holder.addSubview(row)
        row.snp.makeConstraints {
            $0.horizontalEdges.equalToSuperview().inset(22)
            $0.centerY.equalToSuperview().offset(4)
        }
        return holder
    }

    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        let section = sections[path.section]
        let cell = tableView.dequeueReusableCell(withIdentifier: "group", for: path) as! ReportGroupCell
        cell.update(section.groups[path.row], direction: section.direction, total: section.total,
                    first: path.row == 0, last: path.row == section.groups.count - 1)
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
        tableView.deselectRow(at: path, animated: true)
        let section = sections[path.section]
        let group = section.groups[path.row]
        let detail = AnnualCategoryDetailController(date: date, direction: section.direction,
                                                    category: group.category, store: store) { [weak self] in
            guard let self else { return }
            self.loadYear(self.date)
            self.onChange()
        }
        navigationController?.pushViewController(detail, animated: true)
    }
}

/// Lists every entry in one annual income or expense category.
final class AnnualCategoryDetailController: UITableViewController {
    private let date: Date
    private let direction: Direction
    private let category: Category
    private let store: LedgerStore
    private let onChange: () -> Void
    private var days: [LedgerDay] = []
    private var loadTask: Task<Void, Never>?

    init(date: Date, direction: Direction, category: Category, store: LedgerStore,
         onChange: @escaping () -> Void) {
        self.date = date
        self.direction = direction
        self.category = category
        self.store = store
        self.onChange = onChange
        super.init(style: .grouped)
    }
    required init?(coder: NSCoder) { fatalError("Use init(date:direction:category:store:onChange:)") }
    deinit { loadTask?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = category.rawValue + direction.rawValue + "明细"
        tableView.backgroundColor = .canvas
        tableView.separatorStyle = .none
        tableView.sectionHeaderTopPadding = 0
        tableView.sectionFooterHeight = 0.01
        tableView.sectionHeaderHeight = UITableView.automaticDimension
        tableView.estimatedSectionHeaderHeight = 48
        tableView.rowHeight = 66
        tableView.register(LedgerCell.self, forCellReuseIdentifier: "entry")
        reload()
    }

    private func reload() {
        loadTask?.cancel()
        let query = LedgerQuery(year: date, direction: direction, category: category)
        loadTask = Task { [weak self, store] in
            do {
                let entries = try await store.search(query)
                guard let self, !Task.isCancelled else { return }
                days = LedgerDay.group(entries)
                let year = Calendar.ledger.component(.year, from: date)
                let total = entries.reduce(Int64(0)) { $0 + $1.cents }
                let summary = UILabel("\(year) 年  ·  \(entries.count) 笔  ·  ¥" + Money.string(total),
                                      size: 17, weight: .semibold, color: .action)
                summary.textAlignment = .center
                summary.adjustsFontSizeToFitWidth = true
                summary.frame.size.height = 54
                tableView.tableHeaderView = summary
                if entries.isEmpty {
                    let message = UILabel("这一年暂无相关账单", size: 16, color: .secondaryLabel)
                    message.textAlignment = .center
                    message.frame.size.height = 130
                    tableView.tableFooterView = message
                } else {
                    tableView.tableFooterView = nil
                }
                tableView.reloadLedger()
            } catch {
                if !Task.isCancelled { self?.showError(error) }
            }
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { days.count }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { days[section].entries.count }

    override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        let day = days[section]
        return DayHeader(title: day.date.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).year().month().day()),
                         totals: day.totals, width: tableView.bounds.width)
    }

    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        let entries = days[path.section].entries
        let cell = tableView.dequeueReusableCell(withIdentifier: "entry", for: path) as! LedgerCell
        cell.update(entries[path.row], first: path.row == 0, last: path.row == entries.count - 1)
        return cell
    }

    override func tableView(_ tableView: UITableView,
                            trailingSwipeActionsConfigurationForRowAt path: IndexPath) -> UISwipeActionsConfiguration? {
        repeatActions(for: days[path.section].entries[path.row], store: store) { [weak self] _ in
            self?.onChange()
            self?.reload()
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
        tableView.deselectRow(at: path, animated: true)
        let entry = days[path.section].entries[path.row]
        let changed = { [weak self] in
            self?.dismiss(animated: true)
            self?.onChange()
            self?.reload()
        }
        let editor = EntryEditor(entry: entry, editing: true, store: store,
                                 onCancel: { [weak self] in self?.dismiss(animated: true) },
                                 onSaved: { _ in changed() }, onDeleted: changed)
        presentFullScreen(UINavigationController(rootViewController: editor))
    }
}
