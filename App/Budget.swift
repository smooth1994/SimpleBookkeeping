import SnapKit
import UIKit

struct BudgetUsage {
    let limit: Int64
    let spent: Int64
    var remaining: Int64 { limit - spent }
    var fraction: Double { Double(spent) / Double(limit) }
    var progress: Float { Float(min(1, fraction)) }
    var status: String {
        if remaining == 0 { return "已用完" }
        return (remaining > 0 ? "剩余 ¥" : "超出 ¥") + Money.string(abs(remaining))
    }
    var percentage: String {
        if spent > 0 && fraction < 0.01 { return "<1%" }
        if spent > limit && fraction < 1.01 { return ">100%" }
        return "\((spent / limit) * 100 + (spent % limit) * 100 / limit)%"
    }
    var tint: UIColor {
        if remaining < 0 { return .systemRed }
        return fraction >= 0.8 ? .systemOrange : .action
    }

    func dailyAllowance(month: Date, today: Date = Date()) -> (days: Int, cents: Int64)? {
        let calendar = Calendar.ledger
        guard let interval = calendar.dateInterval(of: .month, for: month), today < interval.end else { return nil }
        let start = max(interval.start, calendar.startOfDay(for: today))
        guard let days = calendar.dateComponents([.day], from: start, to: interval.end).day, days > 0 else { return nil }
        return (days, max(0, remaining) / Int64(days))
    }
}

extension MonthlyBudget {
    /// The home screen already has the selected month's entries, so it only needs one pass.
    func overLimitCount(in monthEntries: [LedgerEntry]) -> Int {
        guard !limits.isEmpty else { return 0 }
        var remaining = limits
        for entry in monthEntries where entry.direction == .expense {
            remaining[entry.category]? -= entry.cents
        }
        return remaining.values.filter { $0 < 0 }.count
    }

    func usage(for report: ExpenseReport, category: Category) -> BudgetUsage? {
        guard let limit = limits[category] else { return nil }
        return BudgetUsage(limit: limit, spent: report.group(for: .category(category)).cents)
    }
}

final class BudgetShortcut: UIControl {
    private let detail = UILabel("", size: 14, weight: .medium, color: .action)
    private let bar = UIProgressView(progressViewStyle: .default)
    private let warning = UILabel("", size: 12, weight: .medium, color: .systemRed)

    init() {
        super.init(frame: .zero)
        accessibilityIdentifier = "monthlyBudget"
        isAccessibilityElement = true
        accessibilityLabel = "月度预算"
        accessibilityTraits = .button
        backgroundColor = .paper
        layer.cornerRadius = 16
        let icon = UIImageView(image: UIImage(systemName: "target"))
        icon.tintColor = .action
        let arrow = UIImageView(image: UIImage(systemName: "chevron.right",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)))
        arrow.tintColor = .tertiaryLabel
        let title = UILabel("月度预算", size: 15, weight: .semibold)
        for view in [icon, title, arrow] {
            view.setContentCompressionResistancePriority(.required, for: .horizontal)
            view.setContentHuggingPriority(.required, for: .horizontal)
        }
        detail.textAlignment = .right
        detail.adjustsFontSizeToFitWidth = true
        detail.minimumScaleFactor = 0.6
        warning.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = UIStackView([icon, title, warning, detail, arrow], axis: .horizontal, spacing: 8)
        row.alignment = .center
        let stack = UIStackView([row, bar], spacing: 8)
        stack.isUserInteractionEnabled = false
        addSubview(stack)
        stack.snp.makeConstraints { $0.horizontalEdges.equalToSuperview().inset(15); $0.centerY.equalToSuperview() }
        update(plan: nil, spent: 0, overLimitCount: 0)
    }
    required init?(coder: NSCoder) { fatalError("Use init()") }

    func showUnavailable() {
        update(plan: nil, spent: 0, overLimitCount: 0)
        detail.text = "读取失败，点此重试"
        accessibilityValue = detail.text
    }

    func update(plan: MonthlyBudget?, spent: Int64, overLimitCount: Int) {
        let usage = plan.map { BudgetUsage(limit: $0.total, spent: spent) }
        detail.text = usage?.status ?? "去设置"
        detail.textColor = (usage?.remaining ?? 0) < 0 ? .systemRed : .action
        bar.isHidden = usage == nil
        bar.progressTintColor = usage?.tint
        bar.progress = usage?.progress ?? 0
        warning.isHidden = overLimitCount == 0
        warning.text = "\(overLimitCount) 类超支"
        accessibilityValue = [detail.text, warning.isHidden ? nil : warning.text].compactMap { $0 }.joined(separator: "，")
    }
}

final class BudgetController: UIViewController {
    private let store: LedgerStore
    private var month: Date
    private let onChange: () -> Void
    private let scroll = UIScrollView()
    private let content = UIStackView([], spacing: 14)
    private let selector = UIButton(type: .system)
    private var task: Task<Void, Never>?

    init(month: Date, store: LedgerStore = .shared, onChange: @escaping () -> Void) {
        self.month = month
        self.store = store
        self.onChange = onChange
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("Use init(month:store:onChange:)") }
    deinit { task?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .canvas
        title = "月度预算"
        navigationItem.backButtonTitle = "预算"
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(close))
        let previous = UIButton.symbol("chevron.left", label: "上个月", size: 15) { [weak self] in self?.shift(-1) }
        let next = UIButton.symbol("chevron.right", label: "下个月", size: 15) { [weak self] in self?.shift(1) }
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .bold))
        config.imagePlacement = .trailing
        config.imagePadding = 6
        selector.configuration = config
        selector.accessibilityIdentifier = "budgetMonth"
        previous.accessibilityIdentifier = "budgetPrevious"
        next.accessibilityIdentifier = "budgetNext"
        selector.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let picker = PeriodChooser(selected: self.month) { [weak self] in self?.load($0) }
            self.presentFullScreen(UINavigationController(rootViewController: picker))
        }, for: .touchUpInside)
        let period = UIStackView([previous, selector, next], axis: .horizontal)
        view.addSubview(period)
        period.snp.makeConstraints {
            $0.top.equalTo(view.safeAreaLayoutGuide)
            $0.centerX.equalToSuperview()
            $0.width.equalTo(view.safeAreaLayoutGuide).offset(-32).priority(999)
            $0.width.lessThanOrEqualTo(620)
        }
        view.addSubview(scroll)
        scroll.snp.makeConstraints {
            $0.top.equalTo(period.snp.bottom)
            $0.horizontalEdges.bottom.equalTo(view.safeAreaLayoutGuide)
        }
        scroll.contentLayoutGuide.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor).isActive = true
        scroll.addSubview(content)
        content.snp.makeConstraints {
            $0.verticalEdges.equalTo(scroll.contentLayoutGuide).inset(12)
            $0.centerX.equalTo(scroll.contentLayoutGuide)
            $0.width.equalTo(scroll.frameLayoutGuide).offset(-40).priority(999)
            $0.width.lessThanOrEqualTo(620)
        }
        load(month)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshCalendar),
                                               name: UIApplication.significantTimeChangeNotification, object: nil)
    }

    @objc private func refreshCalendar() { load(month) }

    @objc private func close() { dismiss(animated: true) }

    private func shift(_ offset: Int) {
        if let date = Calendar.ledger.date(byAdding: .month, value: offset, to: month) { load(date) }
    }

    private func load(_ date: Date) {
        task?.cancel()
        month = date
        selector.setTitle(date.budgetMonth, for: .normal)
        navigationItem.rightBarButtonItem = nil
        content.arrangedSubviews.forEach { $0.removeFromSuperview() }
        scroll.setContentOffset(.zero, animated: false)
        task = Task { [weak self, store] in
            do {
                let items = try await store.entries(in: date)
                let plan = try await store.budget(for: date)
                var prior: MonthlyBudget?
                if plan == nil, let last = Calendar.ledger.date(byAdding: .month, value: -1, to: date) {
                    prior = try await store.budget(for: last)
                }
                guard let self, !Task.isCancelled else { return }
                let report = ExpenseReport(month: date, entries: items)
                self.render(plan, prior: prior, report: report)
                for case let detail as ExpenseReportController in self.navigationController?.viewControllers ?? [] {
                    detail.update(report)
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                let message = UILabel("无法读取这个月的预算，请重试。", size: 15, color: .secondaryLabel, lines: 0)
                let retry = UIButton.ledger("重新加载", primary: false) { [weak self] in self?.load(date) }
                self.content.addArrangedSubview(message)
                self.content.addArrangedSubview(retry)
            }
        }
    }

    private func render(_ plan: MonthlyBudget?, prior: MonthlyBudget?, report: ExpenseReport) {
        if let plan {
            let edit = UIAction(title: "编辑") { [weak self] _ in self?.edit(plan) }
            navigationItem.rightBarButtonItem = UIBarButtonItem(primaryAction: edit)
            content.addArrangedSubview(summary(BudgetUsage(limit: plan.total, spent: report.total)))
            if plan.limits.isEmpty {
                let add = UIButton.ledger("添加分类预算", icon: "plus", primary: false) { [weak self] in self?.edit(plan) }
                content.addArrangedSubview(add)
            }
        } else {
            let heading = UILabel("这个月还没有预算", size: 21, weight: .bold)
            let note = UILabel("已支出 ¥" + Money.string(report.total), size: 16, color: .secondaryLabel)
            note.fitAmount(16)
            let start = UIButton.ledger("设置月度预算", icon: "plus") { [weak self] in self?.edit(nil) }
            start.accessibilityIdentifier = "startBudget"
            content.addArrangedSubview(UIStackView([heading, note, start], spacing: 14))
            if let prior {
                let copy = UIButton.ledger("沿用上月预算  ¥" + Money.string(prior.total), primary: false) { [weak self] in
                    self?.edit(prior, copying: true)
                }
                copy.accessibilityIdentifier = "copyBudget"
                content.addArrangedSubview(copy)
            }
        }
        let limits = plan?.limits ?? [:]
        let tracked = limits.keys.sorted {
            let a = plan?.usage(for: report, category: $0)?.fraction ?? 0
            let b = plan?.usage(for: report, category: $1)?.fraction ?? 0
            return a == b ? $0.rawValue < $1.rawValue : a > b
        }
        let other = report.categories.compactMap { group -> Category? in
            guard case .category(let category) = group.filter, limits[category] == nil else { return nil }
            return category
        }
        for (name, categories) in [("分类预算", tracked), (plan == nil ? "分类支出" : "未设限额的支出", other)] where !categories.isEmpty {
            let label = UILabel(name, size: 19, weight: .bold)
            label.snp.makeConstraints { $0.height.equalTo(34) }
            content.addArrangedSubview(label)
            let rows = UIStackView(categories.map { categoryRow($0, plan: plan, report: report) })
            rows.backgroundColor = .paper
            rows.layer.cornerRadius = 18
            content.addArrangedSubview(rows)
        }
        content.addArrangedSubview(UILabel("全部支出都计入月预算，收入不抵扣支出。点分类可查看明细。", size: 13, color: .secondaryLabel, lines: 0))
    }

    private func summary(_ usage: BudgetUsage) -> UIView {
        let title = UILabel(usage.remaining < 0 ? "超出预算" : "剩余预算", size: 15, color: .white)
        let amount = UILabel("¥" + Money.string(abs(usage.remaining)), size: 36, color: usage.remaining < 0 ? .apricot : .white)
        amount.fitAmount(36, weight: .bold)
        amount.accessibilityIdentifier = "budgetBalance"
        let amounts = UILabel("已用 ¥\(Money.string(usage.spent))  /  ¥\(Money.string(usage.limit))", size: 14, color: .white)
        amounts.fitAmount(14, weight: .medium)
        let ratio = UILabel(usage.percentage, size: 14, weight: .bold, color: .white)
        ratio.setContentCompressionResistancePriority(.required, for: .horizontal)
        let values = UIStackView([amounts, ratio], axis: .horizontal, spacing: 8)
        let bar = UIProgressView(progressViewStyle: .default)
        bar.trackTintColor = .white.withAlphaComponent(0.18)
        bar.progressTintColor = usage.fraction >= 0.8 ? .apricot : UIColor(rgb: 0x86E3BB)
        bar.progress = usage.progress
        bar.snp.makeConstraints { $0.height.equalTo(7) }
        let pace: String
        if let daily = usage.dailyAllowance(month: month) {
            let current = Calendar.ledger.isDate(month, equalTo: Date(), toGranularity: .month)
            pace = (current ? "含今天还剩" : "全月共") + " \(daily.days) 天，日均可用 ¥" + Money.string(daily.cents)
        } else {
            pace = usage.remaining < 0 ? "该月已结束，支出超过预算" : "该月已结束，支出在预算内"
        }
        let caption = UILabel(pace, size: 14, color: .white.withAlphaComponent(0.9), lines: 0)
        let card = UIStackView([title, amount, values, bar, caption], spacing: 10)
        card.setCustomSpacing(3, after: title)
        card.setCustomSpacing(17, after: amount)
        card.setCustomSpacing(15, after: bar)
        card.backgroundColor = .pine
        card.layer.cornerRadius = 23
        card.isLayoutMarginsRelativeArrangement = true
        card.directionalLayoutMargins = .init(top: 20, leading: 20, bottom: 20, trailing: 20)
        return card
    }

    private func categoryRow(_ category: Category, plan: MonthlyBudget?, report: ExpenseReport) -> UIControl {
        let group = report.group(for: .category(category))
        let usage = plan?.usage(for: report, category: category)
        let row = UIControl()
        row.accessibilityIdentifier = "budgetRow." + category.rawValue
        let icon = UIImageView(image: UIImage(systemName: category.symbol))
        icon.contentMode = .center
        icon.tintColor = category.color
        icon.backgroundColor = category.color.withAlphaComponent(0.12)
        icon.layer.cornerRadius = 19
        icon.snp.makeConstraints { $0.size.equalTo(38) }
        let name = UILabel(category.rawValue, size: 16, weight: .semibold)
        name.setContentCompressionResistancePriority(.required, for: .horizontal)
        let info = UILabel(usage?.status ?? ("¥" + Money.string(group.cents)), size: 15,
                           weight: .semibold, color: (usage?.remaining ?? 0) < 0 ? .systemRed : .ink)
        info.adjustsFontSizeToFitWidth = true
        info.textAlignment = .right
        let labels = UIStackView([UIStackView([name, info], axis: .horizontal, spacing: 8)], spacing: 7)
        if let usage {
            let bar = UIProgressView(progressViewStyle: .default)
            bar.progress = usage.progress
            bar.progressTintColor = usage.tint
            bar.trackTintColor = .secondarySystemFill
            let detail = UILabel("¥\(Money.string(group.cents))  /  ¥\(Money.string(usage.limit))", size: 13, color: .secondaryLabel)
            detail.fitAmount(13, weight: .regular)
            labels.addArrangedSubview(bar)
            labels.addArrangedSubview(detail)
        }
        let arrow = UIImageView(image: UIImage(systemName: "chevron.right",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)))
        arrow.tintColor = .tertiaryLabel
        arrow.setContentCompressionResistancePriority(.required, for: .horizontal)
        arrow.setContentHuggingPriority(.required, for: .horizontal)
        let stack = UIStackView([icon, labels, arrow], axis: .horizontal, spacing: 12)
        stack.alignment = .center
        stack.isUserInteractionEnabled = false
        row.addSubview(stack)
        stack.snp.makeConstraints { $0.horizontalEdges.equalToSuperview().inset(15); $0.verticalEdges.equalToSuperview().inset(13) }
        row.isAccessibilityElement = true
        row.accessibilityLabel = category.rawValue + "支出 ¥" + Money.string(group.cents)
        row.accessibilityValue = usage.map { "预算 ¥" + Money.string($0.limit) + "，" + $0.status }
        row.accessibilityTraits = .button
        row.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let detail = ExpenseReportController(report: report, filter: .category(category), store: self.store) { [weak self] in
                self?.changed()
            }
            self.navigationController?.pushViewController(detail, animated: true)
        }, for: .touchUpInside)
        return row
    }

    private func edit(_ plan: MonthlyBudget?, copying: Bool = false) {
        let editor = BudgetEditor(month: month, plan: plan, copying: copying, store: store) { [weak self] in self?.changed() }
        presentFullScreen(UINavigationController(rootViewController: editor))
    }

    private func changed() {
        load(month)
        onChange()
    }
}

extension Date {
    var budgetMonth: String {
        let calendar = Calendar.ledger
        return "\(calendar.component(.year, from: self)) 年 \(calendar.component(.month, from: self)) 月"
    }
}
