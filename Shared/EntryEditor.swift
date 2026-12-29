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
    private var shortcuts: CategoryShortcuts?
    private var isManual: Bool { !updatingEntry && !draftOnly && review == nil }
    private var selectedDirection: Direction { direction.selectedSegmentIndex == 0 ? .expense : .income }
    private var lastSaved: LedgerEntry?
    private var savedCount = 0
    private var saving = false
    private let quickDate = UIButton(type: .system)
    private var dateChosen = false
    private var original: LedgerEntry

    init(entry: LedgerEntry, editing: Bool = false, draftOnly: Bool = false, review: Review? = nil,
         store: LedgerStore = .shared, dateChosen: Bool = false, onCancel: @escaping () -> Void, onSaved: @escaping (LedgerEntry) -> Void,
         onDeleted: (() -> Void)? = nil) {
        self.store = store
        self.dateChosen = dateChosen
        self.entry = entry
        self.original = entry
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
        if isManual, entry.cents > 0 { title = "再记一笔" }
        if !isManual {
            navigationItem.rightBarButtonItem = UIBarButtonItem(title: draftOnly ? "完成" : "保存", style: .done, target: self, action: #selector(save))
        }
        scroll.keyboardDismissMode = .interactive
        view.addSubview(scroll)
        scroll.snp.makeConstraints {
            $0.top.equalTo(view.safeAreaLayoutGuide)
            $0.centerX.equalToSuperview()
            $0.width.equalTo(view.safeAreaLayoutGuide).priority(999)
            $0.width.lessThanOrEqualTo(660)
        }
        if isManual {
            addSaveActions()
        } else {
            scroll.snp.makeConstraints { $0.bottom.equalTo(view.keyboardLayoutGuide.snp.top) }
        }
        let stack = UIStackView([], spacing: isManual ? 12 : 18)
        scroll.addSubview(stack)
        stack.snp.makeConstraints {
            $0.horizontalEdges.equalTo(scroll.contentLayoutGuide).inset(20)
            $0.verticalEdges.equalTo(scroll.contentLayoutGuide).inset(isManual ? 10 : 20)
            $0.width.equalTo(scroll.frameLayoutGuide).offset(-40)
        }
        if let review { stack.addArrangedSubview(reviewCard(review)) }
        direction.accessibilityIdentifier = "entryDirection"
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
        let main = card([direction, money], spacing: isManual ? 12 : 18)
        stack.addArrangedSubview(main)
        merchant.accessibilityIdentifier = "entryMerchant"
        merchant.accessibilityLabel = "商家或对方"
        merchant.text = entry.merchant
        merchant.placeholder = "选填"
        merchant.textAlignment = .right
        note.accessibilityIdentifier = "entryNote"
        note.accessibilityLabel = "备注"
        note.text = entry.note
        note.placeholder = "添加备注（选填）"
        date.accessibilityIdentifier = "entryDate"
        date.date = entry.date
        date.datePickerMode = .dateAndTime
        date.preferredDatePickerStyle = .compact
        date.locale = Locale(identifier: "zh_CN")
        date.calendar = .ledger
        original.date = date.date
        merchant.addTarget(self, action: #selector(suggestCategory), for: .editingChanged)
        note.addTarget(self, action: #selector(suggestCategory), for: .editingChanged)
        direction.addTarget(self, action: #selector(directionChanged), for: .valueChanged)
        category.accessibilityIdentifier = "entryCategory"
        category.showsMenuAsPrimaryAction = true
        if !isManual { category.contentHorizontalAlignment = .trailing }
        var details = [row("商家 / 对方", merchant)]
        if isManual {
            let choices = CategoryShortcuts(menu: category, store: store)
            choices.onSelect = { [weak self] in self?.chooseCategory($0) }
            shortcuts = choices
            main.addArrangedSubview(choices)
            quickDate.accessibilityIdentifier = "quickDate"
            quickDate.addTarget(self, action: #selector(switchDay), for: .touchUpInside)
            date.addTarget(self, action: #selector(dateChanged), for: .valueChanged)
            updateQuickDate()
            let time = UIStackView([quickDate, date], axis: .horizontal, spacing: 4)
            time.alignment = .center
            quickDate.snp.makeConstraints { $0.width.greaterThanOrEqualTo(44); $0.height.equalTo(44) }
            details.append(time)
        } else {
            details += [row("分类", category), row("时间", date)]
        }
        configureMenu()
        details.append(note)
        stack.addArrangedSubview(card(details, spacing: isManual ? 10 : 15))
        if onDeleted != nil {
            let button = UIButton(type: .system)
            button.setTitle("删除这笔账", for: .normal)
            button.setTitleColor(.systemRed, for: .normal)
            button.addTarget(self, action: #selector(confirmDelete), for: .touchUpInside)
            stack.addArrangedSubview(card([button]))
        }
        for field in [amount, merchant, note] {
            if !isManual {
                let bar = UIToolbar()
                bar.items = [UIBarButtonItem(systemItem: .flexibleSpace),
                             UIBarButtonItem(title: "完成", style: .done, target: self, action: #selector(endTyping))]
                bar.sizeToFit()
                field.inputAccessoryView = bar
            } else {
                field.addTarget(self, action: #selector(didEndTyping), for: .editingDidEnd)
            }
            field.addTarget(self, action: #selector(endTyping), for: .editingDidEndOnExit)
            field.addTarget(self, action: #selector(reveal(_:)), for: .editingDidBegin)
            field.clearButtonMode = .whileEditing
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !updatingEntry, review == nil, amount.text?.isEmpty == true { amount.becomeFirstResponder() }
    }

    private func addSaveActions() {
        let next = UIButton.ledger("保存并继续", primary: false) { [weak self] in self?.submit(continuing: true) }
        let save = UIButton.ledger("保存", icon: "checkmark") { [weak self] in self?.save() }
        next.accessibilityIdentifier = "saveAndContinue"
        save.accessibilityIdentifier = "saveEntry"
        let actions = UIStackView([next, save], axis: .horizontal, spacing: 12)
        actions.distribution = .fillEqually
        view.addSubview(actions)
        actions.snp.makeConstraints {
            $0.horizontalEdges.equalTo(scroll).inset(20)
            $0.top.equalTo(scroll.snp.bottom).offset(10)
            $0.bottom.equalTo(view.keyboardLayoutGuide.snp.top).offset(-10)
        }
    }

    private func updateQuickDate() {
        let today = Calendar.ledger.isDateInToday(date.date)
        quickDate.setTitle(today ? "改为昨天" : "改为今天", for: .normal)
        quickDate.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
        quickDate.titleLabel?.adjustsFontSizeToFitWidth = true
        quickDate.titleLabel?.minimumScaleFactor = 0.8
        quickDate.contentHorizontalAlignment = .leading
    }

    @objc private func switchDay() {
        let calendar = Calendar.ledger
        let offset = calendar.isDateInToday(date.date) ? -1 : 0
        let time = calendar.dateComponents([.hour, .minute, .second], from: date.date)
        guard let day = calendar.date(byAdding: .day, value: offset, to: Date()),
              let value = calendar.date(bySettingHour: time.hour ?? 0, minute: time.minute ?? 0,
                                        second: time.second ?? 0, of: day) else { return }
        date.date = value
        dateChanged()
    }

    @objc private func dateChanged() {
        dateChosen = true
        updateQuickDate()
    }

    @objc private func directionChanged() {
        suggestCategory()
        shortcuts?.update(direction: selectedDirection, selected: entry.category)
    }

    @objc private func suggestCategory() {
        guard autoCategorize, merchant.markedTextRange == nil, note.markedTextRange == nil else { return }
        let suggested = Category.infer(from: merchant.text ?? "", details: [note.text ?? ""],
                                       direction: selectedDirection)
        guard entry.category != suggested else { return }
        entry.category = suggested
        configureMenu()
    }

    private func chooseCategory(_ item: Category) {
        autoCategorize = false
        entry.category = item
        configureMenu()
    }

    private func configureMenu() {
        if let shortcuts {
            shortcuts.update(direction: selectedDirection, selected: entry.category)
        } else {
            category.setTitle(entry.category.rawValue + "  ⌄", for: .normal)
        }
        category.menu = UIMenu(children: Category.allCases.map { item in
            UIAction(title: item.rawValue, image: UIImage(systemName: item.symbol),
                     state: item == entry.category ? .on : .off) { [weak self] _ in
                self?.chooseCategory(item)
            }
        })
    }

    private func card(_ children: [UIView], spacing: CGFloat = 10) -> UIStackView {
        let stack = UIStackView(children, spacing: spacing)
        stack.isLayoutMarginsRelativeArrangement = true
        let inset: CGFloat = isManual ? 14 : 17
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: inset, leading: 16, bottom: inset, trailing: 16)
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

    private func finish() {
        if let lastSaved { onSaved(lastSaved) } else { onCancel() }
    }

    @objc private func cancel() {
        guard !saving else { return }
        let text = amount.text ?? ""
        let sameAmount = original.cents == 0 ? text.isEmpty : Money.inputCents(text) == original.cents
        guard !sameAmount || merchant.text != original.merchant || note.text != original.note ||
              selectedDirection != original.direction || date.date != original.date || entry.category != original.category
        else { finish(); return }
        let alert = UIAlertController(title: "放弃未保存的内容？",
                                      message: lastSaved == nil ? nil : "之前保存的账单会保留。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "继续填写", style: .cancel))
        alert.addAction(UIAlertAction(title: "放弃", style: .destructive) { [weak self] _ in self?.finish() })
        present(alert, animated: true)
    }

    @objc private func didEndTyping() { navigationItem.rightBarButtonItem = nil }
    @objc private func endTyping() { view.endEditing(true) }
    @objc private func reveal(_ field: UITextField) {
        if isManual {
            let hide = UIBarButtonItem(image: UIImage(systemName: "keyboard.chevron.compact.down"),
                                       style: .plain, target: self, action: #selector(endTyping))
            hide.accessibilityLabel = "收起键盘"
            navigationItem.rightBarButtonItem = hide
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, field.isFirstResponder else { return }
            let rect = field.convert(field.bounds, to: self.scroll).insetBy(dx: 0, dy: -18)
            self.scroll.scrollRectToVisible(rect, animated: true)
        }
    }

    @objc private func save() { submit(continuing: false) }

    private func submit(continuing: Bool) {
        guard !saving else { return }
        guard let cents = Money.inputCents(amount.text ?? "") else {
            showError(LedgerError.invalidAmount) { [weak self] in self?.amount.becomeFirstResponder() }
            return
        }
        entry.cents = cents
        entry.merchant = (merchant.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        entry.note = note.text ?? ""
        entry.date = date.date
        entry.direction = selectedDirection
        if draftOnly { onSaved(entry); return }
        setBusy(true)
        Task {
            defer { setBusy(false) }
            do {
                switch try await store.save(entry, editing: updatingEntry) {
                case .saved(let saved):
                    if continuing { startNext(after: saved) } else { onSaved(saved) }
                case .duplicate(let existing): onSaved(existing)
                case .similar: break // Only automatic saves check for similar records.
                }
            } catch { showError(error) }
        }
    }

    private func startNext(after saved: LedgerEntry) {
        lastSaved = saved
        savedCount += 1
        entry = LedgerEntry(direction: saved.direction, date: dateChosen ? saved.date : Date())
        original = entry
        autoCategorize = true
        amount.text = ""
        merchant.text = ""
        note.text = ""
        date.date = entry.date
        original.date = date.date
        updateQuickDate()
        configureMenu()
        title = "已记 \(savedCount) 笔"
        navigationItem.leftBarButtonItem?.title = "完成"
        scroll.setContentOffset(.zero, animated: false)
        amount.becomeFirstResponder()
        UIAccessibility.post(notification: .announcement, argument: "已保存 " + saved.signedAmount + "，请填写下一笔")
    }

    private func setBusy(_ busy: Bool) {
        saving = busy
        navigationController?.isModalInPresentation = busy
        navigationController?.view.isUserInteractionEnabled = !busy
    }

    @objc private func confirmDelete() {
        guard !saving, onDeleted != nil else { return }
        presentDeletionPrompt(for: original) { [weak self] in
            guard let self else { return }
            self.setBusy(true)
            Task {
                defer { self.setBusy(false) }
                do {
                    try await self.store.delete(self.entry.id)
                    self.onDeleted?()
                } catch { self.showError(error) }
            }
        }
    }
}

extension UIViewController {
    func presentDeletionPrompt(for entry: LedgerEntry, confirmed: @escaping () -> Void) {
        let time = entry.date.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).year().month().day().hour().minute())
        let message = "\(time)\n\(entry.title)  \(entry.signedAmount)\n\n删除后无法恢复。"
        let prompt = UIAlertController(title: "删除这笔账？", message: message, preferredStyle: .alert)
        prompt.addAction(UIAlertAction(title: "取消", style: .cancel))
        prompt.addAction(UIAlertAction(title: "删除", style: .destructive) { _ in confirmed() })
        present(prompt, animated: true)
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
