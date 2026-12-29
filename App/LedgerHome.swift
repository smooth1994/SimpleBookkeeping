import SnapKit
import UIKit

final class LedgerHome: UIViewController, UITableViewDataSource, UITableViewDelegate {
    var pendingImages: [URL] = []
    private var month = Date()
    private var days: [LedgerDay] = []
    private var loadTask: Task<Void, Never>?
    private let table = UITableView(frame: .zero, style: .grouped)
    private let summary = SummaryCard()
    private let budget = BudgetShortcut()
    private let headerHeight: CGFloat = 354
    private weak var expenseNavigation: UINavigationController?
    private weak var searchScreen: LedgerSearch?
    private let count = UILabel("0 笔", size: 15, color: .secondaryLabel)
    private let notice = UIButton(type: .system)
    private var noticeEntry: LedgerEntry?
    private var hideNotice: Task<Void, Never>?
    private let header = UIView()
    private lazy var empty = EmptyMonth { [weak self] in self?.showHelp() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .canvas
        let column = UIView()
        view.addSubview(column)
        column.snp.makeConstraints {
            $0.verticalEdges.equalTo(view.safeAreaLayoutGuide)
            $0.centerX.equalToSuperview()
            $0.width.equalToSuperview().priority(999)
            $0.width.lessThanOrEqualTo(660)
        }
        let brand = UIImageView(image: UIImage(named: "Brand"))
        brand.layer.cornerRadius = 9
        brand.clipsToBounds = true
        column.addSubview(brand)
        brand.snp.makeConstraints { $0.top.equalToSuperview().inset(14); $0.leading.equalToSuperview().inset(21); $0.size.equalTo(34) }
        let title = UILabel(Bundle.ledgerDisplayName, size: 27, weight: .bold)
        column.addSubview(title)
        title.snp.makeConstraints { $0.leading.equalTo(brand.snp.trailing).offset(9); $0.centerY.equalTo(brand) }
        let menu = UIButton(type: .system)
        menu.setImage(UIImage(systemName: "line.3.horizontal"), for: .normal)
        menu.addAction(UIAction { [weak self] _ in self?.showFiles() }, for: .touchUpInside)
        menu.tintColor = .action
        menu.accessibilityIdentifier = "ledgerMenu"
        menu.accessibilityLabel = Bundle.ledgerDisplayName + "，打开数据菜单"
        menu.contentHorizontalAlignment = .trailing
        title.isAccessibilityElement = false
        column.addSubview(menu)
        menu.snp.makeConstraints {
            $0.leading.equalTo(brand)
            $0.trailing.equalTo(title.snp.trailing).offset(30)
            $0.centerY.equalTo(brand)
            $0.height.equalTo(44)
        }
        let help = UIButton.symbol("questionmark.circle", label: "记账指南", size: 21) { [weak self] in self?.showHelp() }
        column.addSubview(help)
        help.snp.makeConstraints { $0.centerY.equalTo(brand); $0.trailing.equalToSuperview().inset(11) }
        let footer = makeFooter()
        column.addSubview(footer)
        footer.snp.makeConstraints { $0.horizontalEdges.bottom.equalToSuperview() }
        let footerBackground = UIView()
        footerBackground.backgroundColor = .paper
        view.insertSubview(footerBackground, belowSubview: column)
        footerBackground.snp.makeConstraints {
            $0.horizontalEdges.bottom.equalToSuperview(); $0.top.equalTo(footer)
        }
        column.addSubview(table)
        table.snp.makeConstraints {
            $0.top.equalTo(brand.snp.bottom).offset(15)
            $0.horizontalEdges.equalToSuperview()
            $0.bottom.equalTo(footer.snp.top)
        }
        table.backgroundColor = .clear
        table.separatorStyle = .none
        table.sectionHeaderTopPadding = 0
        table.sectionFooterHeight = 0.01
        table.rowHeight = 66
        table.sectionHeaderHeight = UITableView.automaticDimension
        table.estimatedSectionHeaderHeight = 48
        table.register(LedgerCell.self, forCellReuseIdentifier: "entry")
        table.dataSource = self
        table.delegate = self
        table.refreshControl = UIRefreshControl()
        table.refreshControl?.addAction(UIAction { [weak self] _ in self?.reload() }, for: .valueChanged)
        makeHeader()
        reload()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        reviewPendingImages()
    }

    private func makeHeader() {
        header.addSubview(summary)
        summary.snp.makeConstraints { $0.top.equalToSuperview().inset(8); $0.horizontalEdges.equalToSuperview().inset(20) }
        summary.onChoose = { [weak self] in self?.chooseMonth() }
        summary.onToday = { [weak self] in self?.changeMonth(Date()) }
        summary.onShift = { [weak self] direction in
            guard let self, let date = Calendar.ledger.date(byAdding: .month, value: direction, to: self.month) else { return }
            self.changeMonth(date)
        }
        summary.update(date: month, totals: LedgerTotals([]))
        header.addSubview(budget)
        budget.snp.makeConstraints {
            $0.top.equalTo(summary.snp.bottom).offset(12)
            $0.horizontalEdges.equalTo(summary)
            $0.height.equalTo(56)
        }
        budget.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let screen = BudgetController(month: self.month) { [weak self] in
                self?.notice.isHidden = true
                self?.reload()
            }
            let navigation = UINavigationController(rootViewController: screen)
            navigation.view.tintColor = .action
            self.presentFullScreen(navigation)
        }, for: .touchUpInside)
        let label = UILabel("账单明细", size: 21, weight: .bold)
        header.addSubview(label)
        label.snp.makeConstraints { $0.top.equalTo(budget.snp.bottom).offset(19); $0.leading.equalTo(summary) }
        let search = UIButton.symbol("magnifyingglass", label: "搜索账单", size: 19) { [weak self] in
            self?.showSearch()
        }
        search.accessibilityIdentifier = "searchLedger"
        header.addSubview(search)
        search.snp.makeConstraints { $0.centerY.equalTo(label); $0.trailing.equalTo(summary).offset(10) }
        let calendar = UIButton.symbol("calendar", label: "收支日历") { [weak self] in
            guard let self else { return }
            let screen = LedgerCalendarController(month: self.month) { [weak self] in self?.refreshAfterChange() }
            self.presentFullScreen(UINavigationController(rootViewController: screen))
        }
        calendar.accessibilityIdentifier = "ledgerCalendar"
        header.addSubview(calendar)
        calendar.snp.makeConstraints { $0.centerY.equalTo(label); $0.trailing.equalTo(search.snp.leading) }
        header.addSubview(count)
        count.adjustsFontSizeToFitWidth = true
        count.snp.makeConstraints {
            $0.leading.greaterThanOrEqualTo(label.snp.trailing).offset(6)
            $0.trailing.equalTo(calendar.snp.leading).offset(-2)
            $0.centerY.equalTo(label)
        }
        header.addSubview(empty)
        empty.snp.makeConstraints { $0.horizontalEdges.equalToSuperview(); $0.top.equalTo(label.snp.bottom).offset(12) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutHeader()
    }

    private func layoutHeader() {
        let available = table.bounds.height - headerHeight
        empty.fit(availableHeight: available)
        let extra: CGFloat = days.isEmpty ? (available < 250 ? 140 : 266) : 0
        let size = CGSize(width: table.bounds.width, height: headerHeight + extra)
        guard size.width > 0, header.frame.size != size else { return }
        header.frame.size = size
        table.tableHeaderView = header
    }

    private func makeFooter() -> UIView {
        let album = UIButton.ledger("从相册记账", icon: "photo.on.rectangle.angled") { [weak self] in self?.choosePhoto() }
        let manual = UIButton.ledger("手动记", icon: "plus", primary: false) { [weak self] in self?.showEditor(LedgerEntry()) }
        manual.accessibilityIdentifier = "manualEntry"
        manual.snp.makeConstraints { $0.width.equalTo(112) }
        let actions = UIStackView([album, manual], axis: .horizontal, spacing: 12)
        let lock = UIImageView(image: UIImage(systemName: "lock.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11)))
        lock.tintColor = .secondaryLabel
        let tip = UIStackView([lock, UILabel("仅在本机识别，不保存原图", size: 12, color: .secondaryLabel)], axis: .horizontal, spacing: 6)
        tip.alignment = .center
        let tipHolder = UIView()
        tipHolder.addSubview(tip)
        tip.snp.makeConstraints { $0.centerX.verticalEdges.equalToSuperview() }
        notice.backgroundColor = UIColor.action.withAlphaComponent(0.09)
        notice.layer.cornerRadius = 13
        notice.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
        notice.titleLabel?.adjustsFontSizeToFitWidth = true
        notice.isHidden = true
        notice.snp.makeConstraints { $0.height.equalTo(44).priority(999) }
        notice.addAction(UIAction { [weak self] _ in
            guard let self, let entry = self.noticeEntry else { return }
            self.showEditor(entry, editing: true)
        }, for: .touchUpInside)
        let stack = UIStackView([notice, actions, tipHolder], spacing: 12)
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 14, leading: 20, bottom: 9, trailing: 20)
        return stack
    }

    func reload() {
        guard isViewLoaded else { return }
        searchScreen?.refresh()
        loadTask?.cancel()
        loadTask = Task { [weak self] in
            guard let self else { return }
            defer { self.table.refreshControl?.endRefreshing() }
            do {
                let displayedMonth = self.month
                let items = try await LedgerStore.shared.entries(in: displayedMonth)
                // A damaged budget must not prevent access to bills or CSV export.
                let budgetResult: Result<MonthlyBudget?, Error>
                do { budgetResult = .success(try await LedgerStore.shared.budget(for: displayedMonth)) }
                catch { budgetResult = .failure(error) }
                guard !Task.isCancelled else { return }
                self.days = LedgerDay.group(items)
                self.empty.isHidden = !items.isEmpty
                self.count.text = "\(items.count) 笔"
                let totals = LedgerTotals(items)
                self.summary.update(date: displayedMonth, totals: totals)
                switch budgetResult {
                case .success(let plan):
                    self.budget.update(plan: plan, spent: totals.expense, overLimitCount: plan?.overLimitCount(in: items) ?? 0)
                case .failure:
                    self.budget.showUnavailable()
                }
                self.summary.onExpense = { [weak self] in
                    self?.showExpenses(ExpenseReport(month: displayedMonth, entries: items))
                }
                if let navigation = self.expenseNavigation {
                    let report = ExpenseReport(month: displayedMonth, entries: items)
                    for case let screen as ExpenseReportController in navigation.viewControllers {
                        screen.update(report)
                    }
                }
                self.layoutHeader()
                self.table.reloadLedger()
            } catch {
                if !Task.isCancelled { self.showError(error) }
            }
        }
    }

    private func refreshAfterChange() {
        hideNotice?.cancel()
        noticeEntry = nil
        notice.isHidden = true
        reload()
    }

    private func changeMonth(_ date: Date) {
        month = date
        notice.isHidden = true
        reload()
        table.setContentOffset(.zero, animated: false)
    }

    private func showFiles() {
        let menu = LedgerFiles(month: month) { [weak self] date, message in
            if let date { self?.changeMonth(date) }
            self?.showNotice(message, entry: nil)
        }
        menu.open(in: self)
    }

    private func showSearch() {
        let screen = LedgerSearch(month: month) { [weak self] in
            self?.refreshAfterChange()
        }
        searchScreen = screen
        let navigation = UINavigationController(rootViewController: screen)
        navigation.view.tintColor = .action
        presentFullScreen(navigation)
    }

    private func showExpenses(_ report: ExpenseReport) {
        let screen = ExpenseReportController(report: report) { [weak self] in
            self?.refreshAfterChange()
        }
        let navigation = UINavigationController(rootViewController: screen)
        navigation.view.tintColor = .action
        expenseNavigation = navigation
        presentFullScreen(navigation)
    }

    private func chooseMonth() {
        let screen = PeriodChooser(selected: month) { [weak self] date in self?.changeMonth(date) }
        let navigation = UINavigationController(rootViewController: screen)
        presentFullScreen(navigation)
    }

    private func showHelp() { presentFullScreen(UINavigationController(rootViewController: GuideView())) }

    func showEditor(_ entry: LedgerEntry, editing: Bool = false, review: Review? = nil) {
        let editor = EntryEditor(entry: entry, editing: editing, review: review, onCancel: { [weak self] in
            self?.dismiss(animated: true)
        }, onSaved: { [weak self] saved in
            self?.dismiss(animated: true)
            self?.saved(saved, message: editing ? "已更新" : "已记账", keepPosition: editing)
        }, onDeleted: editing ? { [weak self] in
            self?.dismiss(animated: true)
            self?.refreshAfterChange()
        } : nil)
        presentFullScreen(UINavigationController(rootViewController: editor))
    }

    func showBatch(_ batch: BatchReview) {
        let controller = BatchReviewController(batch: batch, onCancel: { [weak self] in
            self?.dismiss(animated: true)
        }, onSaved: { [weak self] entries in
            guard let self else { return }
            self.dismiss(animated: true)
            self.changeMonth(entries.map(\.date).max() ?? self.month)
            self.showNotice(entries.isEmpty ? "已记过，未重复添加" : "已记账 \(entries.count) 笔", entry: nil)
        })
        presentFullScreen(UINavigationController(rootViewController: controller))
    }

    func saved(_ entry: LedgerEntry, message: String, keepPosition: Bool = false) {
        if keepPosition, Calendar.ledger.isDate(entry.date, equalTo: month, toGranularity: .month) {
            reload()
        } else {
            changeMonth(entry.date)
        }
        showNotice("\(message)  \(entry.signedAmount)    查看 ›", entry: entry)
    }

    private func showNotice(_ message: String, entry: LedgerEntry?) {
        noticeEntry = entry
        notice.isUserInteractionEnabled = entry != nil
        notice.setTitle("✓  \(message)", for: .normal)
        notice.isHidden = false
        UIAccessibility.post(notification: .announcement, argument: notice.currentTitle)
        hideNotice?.cancel()
        hideNotice = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            self?.notice.isHidden = true
            self?.noticeEntry = nil
        }
    }

    func numberOfSections(in tableView: UITableView) -> Int { days.count }
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { days[section].entries.count }
    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "entry", for: indexPath) as! LedgerCell
        let items = days[indexPath.section].entries
        cell.update(items[indexPath.row], first: indexPath.row == 0, last: indexPath.row == items.count - 1)
        return cell
    }
    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        let day = days[section]
        let date = day.date
        let prefix = Calendar.ledger.isDateInToday(date) ? "今天  " : (Calendar.ledger.isDateInYesterday(date) ? "昨天  " : "")
        let text = date.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).month().day().weekday())
        return DayHeader(title: prefix + text, totals: day.totals, width: tableView.bounds.width)
    }
    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt path: IndexPath) -> UISwipeActionsConfiguration? {
        ledgerActions(for: days[path.section].entries[path.row], onDeleted: { [weak self] in
            self?.refreshAfterChange()
        }) { [weak self] in
            self?.saved($0, message: "已记账")
        }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        showEditor(days[indexPath.section].entries[indexPath.row], editing: true)
    }
}
