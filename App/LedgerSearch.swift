import SnapKit
import UIKit

final class LedgerSearch: UIViewController, UITableViewDataSource, UITableViewDelegate, UITextFieldDelegate {
    private let homeMonth: Date
    private let store: LedgerStore
    private let onChange: () -> Void
    private var query = LedgerQuery()
    private var days: [LedgerDay] = []
    private var searchTask: Task<Void, Never>?
    private let field = UISearchTextField()
    private let month = UIButton(type: .system)
    private let direction = UIButton(type: .system)
    private let category = UIButton(type: .system)
    private let table = UITableView(frame: .zero, style: .grouped)
    private let totals = TotalsView()
    private let count = UILabel("", size: 14, weight: .medium)
    private let empty = UILabel("", size: 16, color: .secondaryLabel, lines: 0)
    private let spinner = UIActivityIndicatorView(style: .medium)

    init(month: Date, store: LedgerStore = .shared, onChange: @escaping () -> Void) {
        homeMonth = month
        self.store = store
        self.onChange = onChange
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("Use init(month:store:onChange:)") }
    deinit { searchTask?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "搜索账单"
        view.backgroundColor = .canvas
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(close))
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "重置", style: .plain, target: self, action: #selector(reset))

        field.placeholder = "商家、备注、分类或准确金额"
        field.accessibilityLabel = "搜索账单"
        field.accessibilityIdentifier = "ledgerQuery"
        field.autocorrectionType = .no
        field.returnKeyType = .search
        field.delegate = self
        field.addTarget(self, action: #selector(textChanged), for: .editingChanged)
        field.snp.makeConstraints { $0.height.equalTo(44) }

        month.accessibilityIdentifier = "monthFilter"
        direction.accessibilityIdentifier = "directionFilter"
        category.accessibilityIdentifier = "categoryFilter"
        let filters = UIStackView([month, direction, category], axis: .horizontal, spacing: 8)
        filters.distribution = .fillEqually
        filters.snp.makeConstraints { $0.height.equalTo(40) }
        count.setContentCompressionResistancePriority(.required, for: .horizontal)
        let summary = UIStackView([totals, UIView(), count], axis: .horizontal, spacing: 6)
        summary.alignment = .center
        summary.backgroundColor = UIColor.action.withAlphaComponent(0.07)
        summary.layer.cornerRadius = 14
        summary.isLayoutMarginsRelativeArrangement = true
        summary.directionalLayoutMargins = .init(top: 14, leading: 12, bottom: 14, trailing: 12)
        let panel = UIStackView([field, filters, summary], spacing: 12)
        view.addSubview(panel)
        panel.snp.makeConstraints {
            $0.horizontalEdges.equalTo(view.safeAreaLayoutGuide).inset(20)
            $0.top.equalTo(view.safeAreaLayoutGuide).offset(12)
        }

        table.backgroundColor = .clear
        table.keyboardDismissMode = .onDrag
        table.rowHeight = 66
        table.sectionHeaderTopPadding = 0
        table.sectionHeaderHeight = UITableView.automaticDimension
        table.estimatedSectionHeaderHeight = 56
        table.sectionFooterHeight = 0.01
        table.separatorStyle = .none
        table.register(LedgerCell.self, forCellReuseIdentifier: "entry")
        table.dataSource = self
        table.delegate = self
        table.accessibilityIdentifier = "searchResults"
        view.addSubview(table)
        table.snp.makeConstraints {
            $0.top.equalTo(panel.snp.bottom).offset(4)
            $0.horizontalEdges.equalTo(view.safeAreaLayoutGuide)
            $0.bottom.equalTo(view.keyboardLayoutGuide.snp.top)
        }

        empty.textAlignment = .center
        view.addSubview(empty)
        view.addSubview(spinner)
        empty.snp.makeConstraints { $0.center.equalTo(table); $0.width.lessThanOrEqualTo(panel) }
        spinner.snp.makeConstraints { $0.center.equalTo(table) }
        configureFilters()
        refresh()
    }

    @objc private func close() { dismiss(animated: true) }

    @objc private func reset() {
        field.text = nil
        query = LedgerQuery()
        configureFilters()
        refresh()
    }

    @objc private func textChanged() {
        guard field.markedTextRange == nil else { return }
        query.text = field.text ?? ""
        navigationItem.rightBarButtonItem?.isEnabled = query != LedgerQuery()
        refresh(debounce: true)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        field.resignFirstResponder()
        textChanged()
        return true
    }

    private func configureFilters() {
        navigationItem.rightBarButtonItem?.isEnabled = query != LedgerQuery()
        let format = Date.FormatStyle.dateTime.locale(Locale(identifier: "zh_CN")).year().month()
        let selectedHome = query.month.map { Calendar.ledger.isDate($0, equalTo: homeMonth, toGranularity: .month) } ?? false
        let options = [
            UIAction(title: "全部月份", state: query.month == nil ? .on : .off) { [weak self] _ in
                self?.setMonth(nil)
            },
            UIAction(title: homeMonth.formatted(format), state: selectedHome ? .on : .off) { [weak self] _ in
                guard let self else { return }
                self.setMonth(self.homeMonth)
            },
            UIAction(title: "选择月份…", image: UIImage(systemName: "calendar")) { [weak self] _ in
                guard let self else { return }
                self.field.resignFirstResponder()
                let chooser = MonthChooser(selected: self.query.month ?? self.homeMonth) { [weak self] in self?.setMonth($0) }
                let navigation = UINavigationController(rootViewController: chooser)
                self.presentFullScreen(navigation)
            }
        ]
        configure(month, title: query.month?.formatted(format) ?? "全部月份", active: query.month != nil, options: options)
        configurePicker(direction, title: "全部收支", options: Direction.allCases, key: \.direction)
        configurePicker(category, title: "全部分类", options: Category.allCases, key: \.category)
    }

    private func setMonth(_ value: Date?) {
        query.month = value
        configureFilters()
        refresh()
    }

    private func configurePicker<T: RawRepresentable & Equatable>(_ button: UIButton, title: String, options: [T],
                                                                  key: WritableKeyPath<LedgerQuery, T?>) where T.RawValue == String {
        let selected = query[keyPath: key]
        let choices: [T?] = [nil] + options.map { Optional($0) }
        let actions = choices.map { value in
            UIAction(title: value?.rawValue ?? title, state: value == selected ? .on : .off) { [weak self] _ in
                guard let self else { return }
                self.query[keyPath: key] = value
                self.configureFilters()
                self.refresh()
            }
        }
        configure(button, title: selected?.rawValue ?? title, active: selected != nil, options: actions)
    }

    private func configure(_ button: UIButton, title: String, active: Bool, options: [UIAction]) {
        var config = UIButton.Configuration.filled()
        config.title = title
        config.baseBackgroundColor = active ? .pine : .paper
        config.baseForegroundColor = active ? .white : .ink
        config.image = UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
        config.imagePlacement = .trailing
        config.imagePadding = 5
        config.contentInsets = .init(top: 4, leading: 4, bottom: 4, trailing: 4)
        config.titleLineBreakMode = .byClipping
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var output = attributes
            output.font = .systemFont(ofSize: 14, weight: .medium)
            return output
        }
        button.configuration = config
        button.titleLabel?.adjustsFontSizeToFitWidth = true
        button.titleLabel?.minimumScaleFactor = 0.72
        button.menu = UIMenu(children: options)
        button.showsMenuAsPrimaryAction = true
    }

    func refresh(debounce: Bool = false) {
        guard isViewLoaded else { return }
        searchTask?.cancel()
        let request = query
        searchTask = Task { [weak self, store] in
            do {
                if debounce { try await Task.sleep(nanoseconds: 180_000_000) }
                try Task.checkCancellation()
                self?.spinner.startAnimating()
                let rows = try await store.search(request)
                try Task.checkCancellation()
                self?.display(rows, request: request)
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.display([], request: request)
                self.empty.text = "账单读取失败，请重试"
                self.showError(error)
            }
        }
    }

    private func display(_ entries: [LedgerEntry], request: LedgerQuery) {
        spinner.stopAnimating()
        days = LedgerDay.group(entries)
        empty.text = request == LedgerQuery() ? "还没有账单" : "没有匹配的账单\n试试其他关键词或重置筛选"
        empty.isHidden = !entries.isEmpty
        totals.update(LedgerTotals(entries))
        count.text = "\(entries.count) 笔"
        table.reloadData()
        table.setContentOffset(.zero, animated: false)
    }

    func numberOfSections(in tableView: UITableView) -> Int { days.count }
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { days[section].entries.count }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        let day = days[section]
        let title = day.date.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).year().month().day())
        return DayHeader(title: title, totals: day.totals, width: tableView.bounds.width)
    }

    func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "entry", for: path) as! LedgerCell
        let entries = days[path.section].entries
        cell.update(entries[path.row], first: path.row == 0, last: path.row == entries.count - 1)
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
        field.resignFirstResponder()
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
