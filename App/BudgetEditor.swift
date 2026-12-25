import SnapKit
import UIKit

final class BudgetEditor: UIViewController {
    private let month: Date
    private let original: MonthlyBudget?
    private let copying: Bool
    private let store: LedgerStore
    private let onSaved: () -> Void
    private let total = UITextField()
    private var fields: [Category: UITextField] = [:]
    private let status = UILabel("", size: 14, weight: .medium, color: .action, lines: 0)
    private let scroll = UIScrollView()
    private var saving = false

    init(month: Date, plan: MonthlyBudget?, copying: Bool, store: LedgerStore, onSaved: @escaping () -> Void) {
        self.month = month
        original = plan
        self.copying = copying
        self.store = store
        self.onSaved = onSaved
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("Use init(month:plan:copying:store:onSaved:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .canvas
        title = month.budgetMonth
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "取消", style: .plain, target: self, action: #selector(cancel))
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "保存", style: .done, target: self, action: #selector(save))
        navigationItem.rightBarButtonItem?.accessibilityIdentifier = "saveBudget"
        status.accessibilityIdentifier = "allocation"
        status.textAlignment = .center
        view.addSubview(status)
        status.snp.makeConstraints {
            $0.top.equalTo(view.safeAreaLayoutGuide).offset(10)
            $0.horizontalEdges.equalTo(view.safeAreaLayoutGuide).inset(20)
        }
        view.addSubview(scroll)
        scroll.keyboardDismissMode = .interactive
        scroll.snp.makeConstraints {
            $0.top.equalTo(status.snp.bottom).offset(12)
            $0.bottom.equalTo(view.keyboardLayoutGuide.snp.top)
            $0.width.equalTo(view.safeAreaLayoutGuide).priority(999)
            $0.width.lessThanOrEqualTo(660)
            $0.centerX.equalToSuperview()
        }
        let stack = UIStackView([], spacing: 14)
        scroll.addSubview(stack)
        stack.snp.makeConstraints {
            $0.horizontalEdges.equalTo(scroll.contentLayoutGuide).inset(20)
            $0.verticalEdges.equalTo(scroll.contentLayoutGuide).inset(8)
            $0.width.equalTo(scroll.frameLayoutGuide).offset(-40)
        }
        if copying {
            stack.addArrangedSubview(UILabel("已填入上月预算，保存后仅对所选月份生效。", size: 14, color: .secondaryLabel, lines: 0))
        }
        configure(total, name: "月总预算", value: original?.total)
        total.accessibilityIdentifier = "budgetTotal"
        total.placeholder = "0.00"
        total.font = .rounded(32, weight: .bold)
        let money = UIStackView([UILabel("¥", size: 26, weight: .bold, color: .action), total], axis: .horizontal, spacing: 10)
        money.alignment = .center
        let main = card([UILabel("月总预算", size: 16, weight: .semibold), money])
        main.spacing = 6
        stack.addArrangedSubview(main)
        stack.addArrangedSubview(UILabel("分类预算（选填）", size: 18, weight: .bold))
        stack.addArrangedSubview(UILabel("留空表示该分类不限额，支出仍计入月总预算。", size: 13, color: .secondaryLabel, lines: 0))
        let rows = Category.allCases.map { category -> UIView in
            let field = UITextField()
            fields[category] = field
            configure(field, name: category.rawValue + "预算", value: original?.limits[category])
            field.accessibilityIdentifier = "limit." + category.rawValue
            let icon = UIImageView(image: UIImage(systemName: category.symbol))
            icon.contentMode = .center
            icon.tintColor = category.color
            icon.snp.makeConstraints { $0.width.equalTo(26) }
            let label = UILabel(category.rawValue, size: 16, weight: .medium)
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
            let row = UIStackView([icon, label, field], axis: .horizontal, spacing: 10)
            row.alignment = .center
            return row
        }
        stack.addArrangedSubview(card(rows))
        if original != nil && !copying {
            let remove = UIButton(type: .system)
            remove.accessibilityIdentifier = "removeBudget"
            remove.setTitle("删除这个月的预算", for: .normal)
            remove.tintColor = .systemRed
            remove.snp.makeConstraints { $0.height.equalTo(50) }
            remove.addAction(UIAction { [weak self] _ in self?.confirmRemoval() }, for: .touchUpInside)
            stack.addArrangedSubview(remove)
        }
        validate()
    }

    private func card(_ views: [UIView]) -> UIStackView {
        let card = UIStackView(views)
        card.backgroundColor = .paper
        card.layer.cornerRadius = 18
        card.isLayoutMarginsRelativeArrangement = true
        card.directionalLayoutMargins = .init(top: 12, leading: 16, bottom: 12, trailing: 16)
        return card
    }

    private func configure(_ field: UITextField, name: String, value: Int64?) {
        field.accessibilityLabel = name
        field.placeholder = "不限额"
        field.text = value.map { Money.string($0, grouped: false) }
        field.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        field.textAlignment = .right
        field.keyboardType = .decimalPad
        field.clearButtonMode = .whileEditing
        field.font = .rounded(18)
        field.adjustsFontSizeToFitWidth = true
        field.minimumFontSize = 12
        field.snp.makeConstraints { $0.height.equalTo(50) }
        field.addAction(UIAction { [weak self] _ in self?.validate() }, for: .editingChanged)
        let toolbar = UIToolbar()
        toolbar.items = [UIBarButtonItem(systemItem: .flexibleSpace),
                         UIBarButtonItem(title: "收起键盘", style: .done, target: self, action: #selector(endEditing))]
        toolbar.sizeToFit()
        field.inputAccessoryView = toolbar
    }

    @objc private func endEditing() { view.endEditing(true) }

    @discardableResult
    private func validate() -> MonthlyBudget? {
        let amount = Money.inputCents(total.text ?? "")
        var limits: [Category: Int64] = [:]
        var invalid: Category?
        for category in Category.allCases {
            let text = fields[category]?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let value = Money.inputCents(text)
            let error = !text.isEmpty && value == nil
            fields[category]?.textColor = error ? .systemRed : .ink
            if error && invalid == nil { invalid = category }
            limits[category] = value
        }
        let plan = invalid == nil ? amount.flatMap { MonthlyBudget(total: $0, limits: limits) } : nil
        navigationItem.rightBarButtonItem?.isEnabled = plan != nil && !saving
        let empty = total.text?.isEmpty != false
        total.textColor = amount == nil && !empty ? .systemRed : .ink
        status.textColor = plan != nil || empty ? .action : .systemRed
        if let amount {
            let left = amount - limits.values.reduce(0, +)
            if let invalid {
                status.text = invalid.rawValue + "预算须大于零，最多两位小数"
            } else {
                status.text = (left < 0 ? "分类合计超出 ¥" : "尚可分配 ¥") + Money.string(abs(left))
            }
        } else {
            status.text = empty ? "请先填写月总预算（元）" : "总预算须大于零，最多 9 位整数、2 位小数"
        }
        return plan
    }

    @objc private func cancel() {
        guard !saving else { return }
        let hasInput = ([total] + Array(fields.values)).contains { $0.hasText }
        if original == nil ? !hasInput : validate() == original {
            dismiss(animated: true)
            return
        }
        let alert = UIAlertController(title: "放弃未保存的预算修改？", message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "继续编辑", style: .cancel))
        alert.addAction(UIAlertAction(title: "放弃", style: .destructive) { [weak self] _ in self?.dismiss(animated: true) })
        present(alert, animated: true)
    }

    private func confirmRemoval() {
        let alert = UIAlertController(title: "删除" + month.budgetMonth + "的预算？",
                                      message: "总预算和分类限额将一并删除，所有账单都会保留。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "删除预算", style: .destructive) { [weak self] _ in self?.commit(nil) })
        present(alert, animated: true)
    }

    @objc private func save() {
        guard let plan = validate() else { return }
        commit(plan)
    }

    private func commit(_ plan: MonthlyBudget?) {
        guard !saving else { return }
        saving = true
        navigationController?.view.isUserInteractionEnabled = false
        Task {
            do {
                try await store.setBudget(plan, for: month)
                dismiss(animated: true, completion: onSaved)
            } catch {
                saving = false
                navigationController?.view.isUserInteractionEnabled = true
                validate()
                showError(error)
            }
        }
    }
}
