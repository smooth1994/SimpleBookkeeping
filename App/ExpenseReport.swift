import SnapKit
import UIKit

struct ExpenseReport {
    enum Filter: Hashable {
        case category(Category)
        case merchant(String)

        var title: String {
            switch self {
            case .category(let category): return category.rawValue
            case .merchant(let name): return name
            }
        }
    }

    struct Group {
        let filter: Filter
        let entries: [LedgerEntry]
        let cents: Int64
        let share: Double

        var percentage: String { reportPercentage(share) }
    }

    let month: Date
    let total: Int64
    let count: Int
    let categories: [Group]
    let merchants: [Group]

    init(month: Date, entries: [LedgerEntry]) {
        self.month = month
        let calendar = Calendar.ledger
        let expenses = entries.filter {
            $0.direction == .expense && calendar.isDate($0.date, equalTo: month, toGranularity: .month)
        }.sorted { $0.date > $1.date }
        let sum = expenses.reduce(Int64(0)) { $0 + $1.cents }
        total = sum
        count = expenses.count

        func groups(_ items: [LedgerEntry], by key: (LedgerEntry) -> Filter) -> [Group] {
            Dictionary(grouping: items, by: key).map { filter, rows in
                let cents = rows.reduce(Int64(0)) { $0 + $1.cents }
                return Group(filter: filter, entries: rows, cents: cents,
                             share: sum > 0 ? Double(cents) / Double(sum) : 0)
            }.sorted {
                $0.cents == $1.cents ? $0.filter.title < $1.filter.title : $0.cents > $1.cents
            }
        }
        categories = groups(expenses) { .category($0.category) }
        merchants = groups(expenses.filter { !$0.merchant.isEmpty }) { .merchant($0.merchant) }
    }

    func group(for filter: Filter) -> Group {
        let groups: [Group]
        switch filter {
        case .category: groups = categories
        case .merchant: groups = merchants
        }
        // Editing the last matching entry can leave an open detail screen empty.
        return groups.first { $0.filter == filter } ?? Group(filter: filter, entries: [], cents: 0, share: 0)
    }
}

final class ExpenseReportController: UITableViewController {
    private var report: ExpenseReport
    private let filter: ExpenseReport.Filter?
    private let store: LedgerStore
    private let onChange: () -> Void
    private var days: [LedgerDay] = []

    init(report: ExpenseReport, filter: ExpenseReport.Filter? = nil, store: LedgerStore = .shared,
         onChange: @escaping () -> Void) {
        self.store = store
        self.report = report
        self.filter = filter
        self.onChange = onChange
        super.init(style: .grouped)
    }
    required init?(coder: NSCoder) { fatalError("Use init(report:filter:onChange:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = filter.map { $0.title + "明细" } ?? "支出分析"
        navigationItem.backButtonTitle = "返回"
        if filter == nil {
            navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(close))
        }
        tableView.backgroundColor = .canvas
        tableView.separatorStyle = .none
        tableView.sectionHeaderTopPadding = 0
        tableView.sectionFooterHeight = 0.01
        tableView.register(LedgerCell.self, forCellReuseIdentifier: "entry")
        tableView.register(ReportGroupCell.self, forCellReuseIdentifier: "group")
        update(report)
    }

    @objc private func close() { dismiss(animated: true) }

    func update(_ report: ExpenseReport) {
        self.report = report
        guard isViewLoaded else { return }
        let group = filter.map(report.group)
        days = LedgerDay.group(group?.entries ?? [])
        let header = ExpenseSummary(report: report, group: group)
        header.frame.size = CGSize(width: tableView.bounds.width, height: 158)
        tableView.tableHeaderView = header
        let empty = (group?.entries.count ?? report.count) == 0
        if empty {
            let message = UILabel(filter == nil ? "这个月还没有支出" : "该月暂无相关支出", size: 16, color: .secondaryLabel)
            message.textAlignment = .center
            message.frame.size.height = 130
            tableView.tableFooterView = message
        } else {
            tableView.tableFooterView = nil
        }
        tableView.reloadData()
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        if filter != nil { return days.count }
        if report.categories.isEmpty { return 0 }
        return report.merchants.isEmpty ? 1 : 2
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if filter != nil { return days[section].entries.count }
        return section == 0 ? report.categories.count : min(10, report.merchants.count)
    }

    override func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat { 56 }

    override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        let heading: String
        let detail: String
        if filter != nil {
            let day = days[section]
            heading = day.date.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).month().day().weekday())
            detail = "¥" + Money.string(day.totals.expense)
        } else {
            heading = section == 0 ? "分类支出" : "商家支出排行"
            detail = section == 0 ? "\(report.categories.count) 类" : "前 \(min(10, report.merchants.count)) 名"
        }
        let title = UILabel(heading, size: filter == nil ? 19 : 15, weight: .semibold)
        let info = UILabel(detail, size: 14, color: .secondaryLabel)
        info.textAlignment = .right
        info.adjustsFontSizeToFitWidth = true
        title.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = UIStackView([title, info], axis: .horizontal, spacing: 8)
        let holder = UIView()
        holder.addSubview(row)
        row.snp.makeConstraints { $0.horizontalEdges.equalToSuperview().inset(22); $0.centerY.equalToSuperview().offset(4) }
        return holder
    }

    override func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        filter == nil && indexPath.section == 0 ? 82 : 68
    }

    private func group(at path: IndexPath) -> ExpenseReport.Group {
        path.section == 0 ? report.categories[path.row] : report.merchants[path.row]
    }

    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        let last = path.row == tableView.numberOfRows(inSection: path.section) - 1
        if filter != nil {
            let cell = tableView.dequeueReusableCell(withIdentifier: "entry", for: path) as! LedgerCell
            cell.update(days[path.section].entries[path.row], first: path.row == 0, last: last)
            return cell
        }
        let cell = tableView.dequeueReusableCell(withIdentifier: "group", for: path) as! ReportGroupCell
        cell.update(group(at: path), rank: path.section == 0 ? nil : path.row + 1, first: path.row == 0, last: last)
        return cell
    }

    override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt path: IndexPath) -> UISwipeActionsConfiguration? {
        guard filter != nil else { return nil }
        return repeatActions(for: days[path.section].entries[path.row], store: store) { [weak self] _ in self?.onChange() }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
        tableView.deselectRow(at: path, animated: true)
        if filter == nil {
            let detail = ExpenseReportController(report: report, filter: group(at: path).filter, store: store, onChange: onChange)
            navigationController?.pushViewController(detail, animated: true)
            return
        }
        let changed = { [weak self] in
            self?.dismiss(animated: true)
            self?.onChange()
        }
        let editor = EntryEditor(entry: days[path.section].entries[path.row], editing: true, store: store,
                                 onCancel: { [weak self] in self?.dismiss(animated: true) },
                                 onSaved: { _ in changed() }, onDeleted: changed)
        presentFullScreen(UINavigationController(rootViewController: editor))
    }
}

private final class ExpenseSummary: UIView {
    init(report: ExpenseReport, group: ExpenseReport.Group?) {
        super.init(frame: .zero)
        let card = UIView()
        card.backgroundColor = .pine
        card.layer.cornerRadius = 23
        card.layer.cornerCurve = .continuous
        addSubview(card)
        card.snp.makeConstraints {
            $0.horizontalEdges.equalToSuperview().inset(20)
            $0.top.equalToSuperview().inset(14)
            $0.bottom.equalToSuperview()
        }
        let date = report.month.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).year().month())
        let title = UILabel(date + (group == nil ? "  ·  总支出" : "  ·  分类支出"), size: 14, color: .white.withAlphaComponent(0.82))
        if case .merchant = group?.filter { title.text = date + "  ·  商家支出" }
        title.adjustsFontSizeToFitWidth = true
        let amount = UILabel("¥" + Money.string(group?.cents ?? report.total), size: 34, color: .white)
        amount.fitAmount(34, weight: .bold)
        let count = group?.entries.count ?? report.count
        var subtitle = "\(count) 笔支出"
        if let group {
            if let maximum = group.entries.map(\.cents).max() {
                subtitle += "  ·  单笔最高 ¥" + Money.string(maximum)
            }
        } else if !report.merchants.isEmpty {
            subtitle += "  ·  \(report.merchants.count) 家商户"
        }
        let detail = UILabel(subtitle, size: 13, color: .white.withAlphaComponent(0.85))
        detail.adjustsFontSizeToFitWidth = true
        let labels = UIStackView([title, amount, detail], spacing: 7)
        let ring = ExpenseRing(report: report, group: group)
        card.addSubview(ring)
        ring.snp.makeConstraints {
            $0.trailing.equalToSuperview().inset(19)
            $0.centerY.equalToSuperview()
            $0.size.equalTo(92)
        }
        card.addSubview(labels)
        labels.snp.makeConstraints {
            $0.leading.equalToSuperview().inset(20)
            $0.trailing.equalTo(ring.snp.leading).offset(-10)
            $0.centerY.equalToSuperview()
        }
    }
    required init?(coder: NSCoder) { fatalError("Use init(report:group:)") }
}

private final class ExpenseRing: UIView {
    private var segments: [(CGFloat, UIColor)] = []

    init(report: ExpenseReport, group: ExpenseReport.Group?) {
        super.init(frame: .zero)
        backgroundColor = .clear
        contentMode = .redraw
        let label: UILabel
        if let group {
            let color: UIColor
            if case .category(let category) = group.filter { color = category.color } else { color = .apricot }
            segments = [(CGFloat(group.share), color)]
            label = UILabel(group.percentage, size: 16, weight: .semibold, color: .white)
        } else {
            for categoryGroup in report.categories {
                if case .category(let category) = categoryGroup.filter {
                    segments.append((CGFloat(categoryGroup.share), category.color))
                }
            }
            label = UILabel("\(report.categories.count) 类", size: 17, weight: .semibold, color: .white)
        }
        label.adjustsFontSizeToFitWidth = true
        let center = UIStackView([label], spacing: 1)
        center.alignment = .center
        if let group {
            center.addArrangedSubview(UILabel("占全月", size: 10, color: .white.withAlphaComponent(0.85)))
            isAccessibilityElement = true
            accessibilityLabel = "占全月支出 " + group.percentage
        }
        addSubview(center)
        center.snp.makeConstraints { $0.center.equalToSuperview(); $0.width.lessThanOrEqualTo(62) }
    }
    required init?(coder: NSCoder) { fatalError("Use init(report:group:)") }

    override func draw(_ rect: CGRect) {
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        func arc(from: CGFloat, to: CGFloat, color: UIColor) {
            let path = UIBezierPath(arcCenter: center, radius: bounds.midX - 6,
                                    startAngle: from, endAngle: to, clockwise: true)
            color.setStroke()
            path.lineWidth = 11
            path.stroke()
        }
        arc(from: 0, to: .pi * 2, color: .white.withAlphaComponent(0.14))
        var angle: CGFloat = -.pi / 2
        for (share, color) in segments where share > 0 {
            let length = share * 2 * .pi
            let gap = segments.count > 1 ? min(0.025, length / 5) : 0
            arc(from: angle + gap, to: angle + length - gap, color: color)
            angle += length
        }
    }
}

private func reportPercentage(_ share: Double) -> String {
    if share > 0 && share < 0.001 { return "<0.1%" }
    return share.formatted(.percent.precision(.fractionLength(0...1)).locale(Locale(identifier: "zh_CN")))
}

final class ReportGroupCell: UITableViewCell {
    private let chevron = UIImageView(image: UIImage(systemName: "chevron.right",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)))
    private let card = UIView()
    private let icon = UIImageView()
    private let position = UILabel("", size: 16, weight: .bold)
    private let name = UILabel("", size: 16, weight: .semibold)
    private let info = UILabel("", size: 13, color: .secondaryLabel)
    private let amount = UILabel("", size: 17)
    private let bar = UIProgressView(progressViewStyle: .default)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        selectionStyle = .none
        card.backgroundColor = .paper
        card.layer.cornerRadius = 18
        card.layer.cornerCurve = .continuous
        contentView.addSubview(card)
        card.snp.makeConstraints { $0.verticalEdges.equalToSuperview(); $0.horizontalEdges.equalToSuperview().inset(20) }
        let badge = UIView()
        badge.addSubview(icon)
        badge.addSubview(position)
        badge.snp.makeConstraints { $0.size.equalTo(38) }
        position.textAlignment = .center
        position.layer.cornerRadius = 19
        position.clipsToBounds = true
        position.snp.makeConstraints { $0.edges.equalToSuperview() }
        icon.contentMode = .center
        icon.layer.cornerRadius = 19
        icon.clipsToBounds = true
        icon.snp.makeConstraints { $0.edges.equalToSuperview() }
        chevron.tintColor = .tertiaryLabel
        chevron.setContentHuggingPriority(.required, for: .horizontal)
        info.adjustsFontSizeToFitWidth = true
        info.minimumScaleFactor = 0.7
        amount.fitAmount(17)
        amount.textAlignment = .right
        amount.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
        let labels = UIStackView([name, info], spacing: 4)
        let top = UIStackView([labels, amount, chevron], axis: .horizontal, spacing: 8)
        top.alignment = .center
        amount.snp.makeConstraints { $0.width.lessThanOrEqualTo(top).multipliedBy(0.48) }
        bar.trackTintColor = .secondarySystemFill
        bar.snp.makeConstraints { $0.height.equalTo(5).priority(999) }
        let row = UIStackView([badge, UIStackView([top, bar], spacing: 9)], axis: .horizontal, spacing: 12)
        row.alignment = .center
        card.addSubview(row)
        row.snp.makeConstraints { $0.horizontalEdges.equalToSuperview().inset(15); $0.centerY.equalToSuperview() }
        isAccessibilityElement = true
    }
    required init?(coder: NSCoder) { fatalError("Use init(style:reuseIdentifier:)") }

    func update(_ group: ExpenseReport.Group, rank: Int?, first: Bool, last: Bool) {
        configure(group.filter, count: group.entries.count, cents: group.cents, share: group.share,
                  rank: rank, first: first, last: last, direction: .expense)
    }

    func update(_ group: AnnualReport.Group, direction: Direction, total: Int64, first: Bool, last: Bool) {
        let share = total > 0 ? Double(group.cents) / Double(total) : 0
        configure(.category(group.category), count: group.count, cents: group.cents, share: share,
                  rank: nil, first: first, last: last, direction: direction)
    }

    private func configure(_ filter: ExpenseReport.Filter, count: Int, cents: Int64, share: Double,
                           rank: Int?, first: Bool, last: Bool, direction: Direction) {
        accessibilityTraits = .button
        accessibilityHint = "查看" + direction.rawValue + "明细"
        var corners: CACornerMask = []
        if first { corners.formUnion([.layerMinXMinYCorner, .layerMaxXMinYCorner]) }
        if last { corners.formUnion([.layerMinXMaxYCorner, .layerMaxXMaxYCorner]) }
        card.layer.maskedCorners = corners
        name.text = filter.title
        info.text = "\(count) 笔  ·  " + reportPercentage(share)
        amount.text = "¥" + Money.string(cents)
        icon.isHidden = rank != nil
        bar.isHidden = rank != nil
        position.isHidden = rank == nil
        if case .category(let category) = filter {
            icon.image = UIImage(systemName: category.symbol)
            icon.tintColor = category.color
            icon.backgroundColor = category.color.withAlphaComponent(0.13)
            bar.progressTintColor = category.color
            bar.progress = Float(share)
        } else if let rank {
            position.text = String(rank)
            position.textColor = rank <= 3 ? .action : .secondaryLabel
            position.backgroundColor = position.textColor.withAlphaComponent(0.09)
        }
        accessibilityLabel = [name.text, info.text, amount.text].compactMap { $0 }.joined(separator: "，")
    }
}
