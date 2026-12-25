import SnapKit
import UIKit

final class AnnualReportController: UITableViewController {
    private let store: LedgerStore
    private var date: Date
    private let summary = SummaryCard(period: .year)
    private var sections: [AnnualReport.Section] = []
    private var loadTask: Task<Void, Never>?

    init(date: Date, store: LedgerStore) {
        self.date = date
        self.store = store
        super.init(style: .grouped)
    }
    required init?(coder: NSCoder) { fatalError("Use init(date:store:)") }
    deinit { loadTask?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "年度账单"
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(close))
        tableView.backgroundColor = .canvas
        tableView.separatorStyle = .none
        tableView.allowsSelection = false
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
        cell.update(section.groups[path.row], total: section.total, first: path.row == 0, last: path.row == section.groups.count - 1)
        return cell
    }
}
