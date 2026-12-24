import SnapKit
import UIKit

/// Used by both the photo picker and the share extension. No separate draft is persisted.
final class EntryEditor: UIViewController {
    private let store: LedgerStore
    private var entry: LedgerEntry
    private let updatingEntry: Bool
    private var autoCategorize: Bool
    private let draftOnly: Bool
    private let review: Review?
    private let onCancel: () -> Void
    private let onSaved: (LedgerEntry) -> Void
    private let onDeleted: (() -> Void)?
    private let direction = UISegmentedControl(items: Direction.allCases.map(\.rawValue))
    private let amount = UITextField()
    private let merchant = UITextField()
    private let note = UITextField()
    private let date = UIDatePicker()
    private let category = UIButton(type: .system)
    private let scroll = UIScrollView()

    init(entry: LedgerEntry, editing: Bool = false, draftOnly: Bool = false, review: Review? = nil,
         store: LedgerStore = .shared, onCancel: @escaping () -> Void, onSaved: @escaping (LedgerEntry) -> Void,
         onDeleted: (() -> Void)? = nil) {
        self.store = store
        self.entry = entry
        self.updatingEntry = editing
        self.autoCategorize = !editing && entry.category == .other
        self.draftOnly = draftOnly
        self.review = review
        self.onCancel = onCancel
        self.onSaved = onSaved
        self.onDeleted = onDeleted
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("Use init(entry:…)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .canvas
        view.tintColor = .action
        title = updatingEntry ? "编辑账单" : (review == nil ? "手动记账" : "核对账单")
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "取消", style: .plain, target: self, action: #selector(cancel))
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: draftOnly ? "完成" : "保存", style: .done, target: self, action: #selector(save))
        scroll.keyboardDismissMode = .interactive
        view.addSubview(scroll)
        scroll.snp.makeConstraints {
            $0.top.leading.trailing.equalTo(view.safeAreaLayoutGuide)
            $0.bottom.equalTo(view.keyboardLayoutGuide.snp.top)
        }
        let stack = UIStackView([], spacing: 18)
        scroll.addSubview(stack)
        stack.snp.makeConstraints {
            $0.edges.equalTo(scroll.contentLayoutGuide).inset(20)
            $0.width.equalTo(scroll.frameLayoutGuide).offset(-40)
        }
        if let review { stack.addArrangedSubview(reviewCard(review)) }
        direction.selectedSegmentIndex = entry.direction == .expense ? 0 : 1
        amount.placeholder = "0.00"
        amount.text = entry.cents > 0 ? Money.string(entry.cents, grouped: false) : nil
        amount.accessibilityLabel = "金额"
        amount.accessibilityIdentifier = "entryAmount"
        amount.keyboardType = .decimalPad
        amount.font = .rounded(34)
        amount.textColor = .ink
        amount.adjustsFontSizeToFitWidth = true
        amount.minimumFontSize = 18
        let symbol = UILabel("¥", size: 25, weight: .semibold, color: .action)
        symbol.setContentHuggingPriority(.required, for: .horizontal)
        let money = UIStackView([symbol, amount], axis: .horizontal, spacing: 10)
        money.alignment = .center
        stack.addArrangedSubview(card([direction, money], spacing: 18))
        merchant.accessibilityIdentifier = "entryMerchant"
        merchant.text = entry.merchant
        merchant.placeholder = "选填"
        merchant.textAlignment = .right
        note.text = entry.note
        note.placeholder = "添加备注（选填）"
        date.date = entry.date
        date.datePickerMode = .dateAndTime
        date.preferredDatePickerStyle = .compact
        date.locale = Locale(identifier: "zh_CN")
        date.calendar = .ledger
        merchant.addTarget(self, action: #selector(suggestCategory), for: .editingChanged)
        note.addTarget(self, action: #selector(suggestCategory), for: .editingChanged)
        direction.addTarget(self, action: #selector(suggestCategory), for: .valueChanged)
        category.accessibilityIdentifier = "entryCategory"
        category.showsMenuAsPrimaryAction = true
        category.contentHorizontalAlignment = .trailing
        configureMenu()
        stack.addArrangedSubview(card([row("商家 / 对方", merchant), row("分类", category), row("时间", date), note], spacing: 15))
        if onDeleted != nil {
            let button = UIButton(type: .system)
            button.setTitle("删除这笔账", for: .normal)
            button.setTitleColor(.systemRed, for: .normal)
            button.addTarget(self, action: #selector(confirmDelete), for: .touchUpInside)
            stack.addArrangedSubview(card([button]))
        }
        for field in [amount, merchant, note] {
            let bar = UIToolbar()
            bar.items = [UIBarButtonItem(systemItem: .flexibleSpace),
                         UIBarButtonItem(title: "完成", style: .done, target: self, action: #selector(endTyping))]
            bar.sizeToFit()
            field.inputAccessoryView = bar
            field.addTarget(self, action: #selector(endTyping), for: .editingDidEndOnExit)
            field.addTarget(self, action: #selector(reveal(_:)), for: .editingDidBegin)
            field.clearButtonMode = .whileEditing
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !updatingEntry, review == nil, amount.text?.isEmpty == true { amount.becomeFirstResponder() }
    }

    @objc private func suggestCategory() {
        guard autoCategorize, merchant.markedTextRange == nil, note.markedTextRange == nil else { return }
        let suggested = Category.infer(from: merchant.text ?? "", details: [note.text ?? ""],
                                       direction: direction.selectedSegmentIndex == 0 ? .expense : .income)
        guard entry.category != suggested else { return }
        entry.category = suggested
        configureMenu()
    }

    private func configureMenu() {
        category.setTitle(entry.category.rawValue + "  ⌄", for: .normal)
        category.menu = UIMenu(children: Category.allCases.map { item in
            UIAction(title: item.rawValue, image: UIImage(systemName: item.symbol),
                     state: item == entry.category ? .on : .off) { [weak self] _ in
                self?.autoCategorize = false
                self?.entry.category = item
                self?.configureMenu()
            }
        })
    }

    private func card(_ children: [UIView], spacing: CGFloat = 10) -> UIStackView {
        let stack = UIStackView(children, spacing: spacing)
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 17, leading: 16, bottom: 17, trailing: 16)
        stack.backgroundColor = .paper
        stack.layer.cornerRadius = 18
        return stack
    }

    private func row(_ text: String, _ control: UIView) -> UIView {
        let title = UILabel(text, size: 16)
        title.setContentCompressionResistancePriority(.required, for: .horizontal)
        title.setContentHuggingPriority(.required, for: .horizontal)
        let stack = UIStackView([title, control], axis: .horizontal, spacing: 8)
        stack.alignment = .center
        stack.snp.makeConstraints { $0.height.greaterThanOrEqualTo(38) }
        return stack
    }

    private func reviewCard(_ review: Review) -> UIView {
        let reason = UILabel(review.reason, size: 15, lines: 0)
        guard let image = review.preview else { return card([reason]) }
        let thumbnail = UIImageView(image: image)
        thumbnail.contentMode = .scaleAspectFill
        thumbnail.clipsToBounds = true
        thumbnail.layer.cornerRadius = 8
        thumbnail.snp.makeConstraints { $0.width.equalTo(54); $0.height.equalTo(74) }
        let hint = UILabel("查看原图  ›", size: 14, weight: .medium, color: .action)
        let row = UIStackView([thumbnail, UIStackView([reason, hint], spacing: 7)], axis: .horizontal, spacing: 14)
        row.alignment = .center
        let panel = card([row])
        panel.isAccessibilityElement = true
        panel.accessibilityLabel = review.reason + " 查看原图"
        panel.accessibilityTraits = .button
        panel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(showPreview)))
        return panel
    }

    @objc private func showPreview() {
        guard let image = review?.preview else { return }
        let screen = ImagePreview(image: image)
        presentFullScreen(UINavigationController(rootViewController: screen))
    }

    @objc private func cancel() { onCancel() }
    @objc private func endTyping() { view.endEditing(true) }
    @objc private func reveal(_ field: UITextField) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, field.isFirstResponder else { return }
            let rect = field.convert(field.bounds, to: self.scroll).insetBy(dx: 0, dy: -18)
            self.scroll.scrollRectToVisible(rect, animated: true)
        }
    }

    @objc private func save() {
        guard let cents = Money.cents(amount.text ?? "") else { showError(LedgerError.invalidAmount); return }
        entry.cents = cents
        entry.merchant = (merchant.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        entry.note = note.text ?? ""
        entry.date = date.date
        entry.direction = direction.selectedSegmentIndex == 0 ? .expense : .income
        if draftOnly { onSaved(entry); return }
        setBusy(true)
        Task {
            defer { setBusy(false) }
            do {
                switch try await store.save(entry, editing: updatingEntry) {
                case .saved(let saved): onSaved(saved)
                case .duplicate(let existing): onSaved(existing)
                case .similar: break // Only automatic saves check for similar records.
                }
            } catch { showError(error) }
        }
    }

    private func setBusy(_ busy: Bool) {
        navigationController?.isModalInPresentation = busy
        navigationController?.view.isUserInteractionEnabled = !busy
    }

    @objc private func confirmDelete() {
        let prompt = UIAlertController(title: "删除这笔账？", message: "删除后无法恢复。", preferredStyle: .alert)
        prompt.addAction(UIAlertAction(title: "取消", style: .cancel))
        prompt.addAction(UIAlertAction(title: "删除", style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.setBusy(true)
            Task {
                defer { self.setBusy(false) }
                do {
                    try await self.store.delete(self.entry.id)
                    self.onDeleted?()
                } catch { self.showError(error) }
            }
        })
        presentFullScreen(prompt)
    }
}

final class ImagePreview: UIViewController, UIScrollViewDelegate {
    private let picture: UIImageView
    init(image: UIImage) {
        picture = UIImageView(image: image)
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("Use init(image:)") }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .canvas
        title = "原图"
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "完成", style: .done, target: self, action: #selector(close))
        let scroll = UIScrollView()
        view.addSubview(scroll)
        scroll.snp.makeConstraints { $0.edges.equalTo(view.safeAreaLayoutGuide) }
        scroll.maximumZoomScale = 6
        scroll.delegate = self
        scroll.addSubview(picture)
        picture.contentMode = .scaleAspectFit
        picture.snp.makeConstraints {
            $0.edges.equalTo(scroll.contentLayoutGuide)
            $0.width.equalTo(scroll.frameLayoutGuide)
            if let size = picture.image?.size, size.height > size.width * 3 {
                $0.height.equalTo(picture.snp.width).multipliedBy(size.height / size.width)
            } else {
                $0.height.equalTo(scroll.frameLayoutGuide)
            }
        }
    }
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
    @objc private func close() { dismiss(animated: true) }
}
