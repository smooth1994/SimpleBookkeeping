import SnapKit
import UIKit

enum LedgerPeriod {
    case month, year
}

final class SummaryCard: UIView {
    static let height: CGFloat = 221
    private let period: LedgerPeriod
    var onExpense: (() -> Void)?
    private let expenseButton = UIButton(type: .custom)
    var onChoose: (() -> Void)?
    var onShift: ((Int) -> Void)?
    private let selector = UIButton(type: .system)
    private let today = UIButton(type: .system)
    var onToday: (() -> Void)?
    private let expense = UILabel("0.00", size: 43, color: .white)
    private let income = UILabel("¥0.00", size: 18, color: .white)
    private let balance = UILabel("¥0.00", size: 18, color: .white)

    init(period: LedgerPeriod = .month) {
        self.period = period
        let annual = period == .year
        super.init(frame: .zero)
        let landscape = Landscape()
        landscape.contentMode = .redraw
        landscape.layer.cornerRadius = 25
        landscape.layer.cornerCurve = .continuous
        landscape.clipsToBounds = true
        addSubview(landscape)
        landscape.snp.makeConstraints { $0.edges.equalToSuperview() }
        snp.makeConstraints { $0.height.equalTo(Self.height) }
        layer.shadowColor = UIColor.pine.cgColor
        layer.shadowOffset = CGSize(width: 0, height: 5)
        layer.shadowRadius = 9
        layer.shadowOpacity = 0.10
        var config = UIButton.Configuration.plain()
        config.baseForegroundColor = .white
        config.image = UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .bold))
        config.imagePlacement = .trailing
        config.imagePadding = 6
        config.background.backgroundColor = UIColor.white.withAlphaComponent(0.14)
        config.cornerStyle = .capsule
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { input in
            var text = input; text.font = .systemFont(ofSize: 15, weight: .semibold); return text
        }
        config.contentInsets = .init(top: 6, leading: 10, bottom: 6, trailing: 10)
        selector.configuration = config
        selector.accessibilityIdentifier = annual ? "selectedYear" : "selectedMonth"
        selector.titleLabel?.adjustsFontSizeToFitWidth = true
        selector.titleLabel?.minimumScaleFactor = 0.8
        selector.addAction(UIAction { [weak self] _ in self?.onChoose?() }, for: .touchUpInside)
        addSubview(selector)
        selector.snp.makeConstraints { $0.top.equalToSuperview().inset(17); $0.leading.equalToSuperview().inset(22); $0.height.equalTo(33) }
        let next = UIButton.symbol("chevron.right", label: annual ? "下一年" : "下个月", size: 14, color: .white) { [weak self] in self?.onShift?(1) }
        let previous = UIButton.symbol("chevron.left", label: annual ? "上一年" : "上个月", size: 14, color: .white) { [weak self] in self?.onShift?(-1) }
        addSubview(next); addSubview(previous)
        next.snp.makeConstraints { $0.trailing.equalToSuperview().inset(14); $0.centerY.equalTo(selector) }
        previous.snp.makeConstraints { $0.trailing.equalTo(next.snp.leading); $0.centerY.equalTo(selector) }
        today.setTitle(annual ? "今年" : "本月", for: .normal)
        today.setTitleColor(.white, for: .normal)
        today.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        today.accessibilityLabel = annual ? "回到今年" : "回到本月"
        today.accessibilityIdentifier = annual ? "returnToCurrentYear" : "returnToCurrentMonth"
        today.addAction(UIAction { [weak self] _ in self?.onToday?() }, for: .touchUpInside)
        addSubview(today)
        today.snp.makeConstraints {
            $0.size.equalTo(44)
            $0.centerY.equalTo(selector)
            $0.trailing.equalTo(previous.snp.leading)
            $0.leading.greaterThanOrEqualTo(selector.snp.trailing)
        }
        for direction in [UISwipeGestureRecognizer.Direction.left, .right] {
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(swiped(_:)))
            swipe.direction = direction
            addGestureRecognizer(swipe)
        }
        let label = UILabel(annual ? "总支出（元）" : "月支出（元）", size: 15, color: .white.withAlphaComponent(0.85))
        addSubview(label)
        label.snp.makeConstraints { $0.top.equalToSuperview().inset(68); $0.leading.equalTo(selector) }
        expense.fitAmount(43, weight: .bold)
        addSubview(expense)
        expense.snp.makeConstraints {
            $0.top.equalTo(label.snp.bottom).offset(1); $0.leading.equalTo(selector); $0.trailing.equalToSuperview().inset(47)
        }
        if annual {
            expense.accessibilityIdentifier = "annualExpense"
            income.accessibilityIdentifier = "annualIncome"
            balance.accessibilityIdentifier = "annualBalance"
        } else {
            let arrow = UIImageView(image: UIImage(systemName: "chevron.right",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)))
            arrow.tintColor = .white.withAlphaComponent(0.9)
            addSubview(arrow)
            arrow.snp.makeConstraints { $0.leading.equalTo(label.snp.trailing).offset(2); $0.centerY.equalTo(label) }
            addSubview(expenseButton)
            expenseButton.snp.makeConstraints {
                $0.top.equalTo(label).offset(-6)
                $0.bottom.equalTo(expense).offset(4)
                $0.horizontalEdges.equalToSuperview().inset(12)
            }
            label.isAccessibilityElement = false
            expense.isAccessibilityElement = false
            expenseButton.accessibilityLabel = "月支出"
            expenseButton.accessibilityHint = "查看支出分类和明细"
            expenseButton.accessibilityIdentifier = "monthlyExpense"
            expenseButton.addAction(UIAction { [weak self] _ in self?.onExpense?() }, for: .touchUpInside)
        }
        let divider = UIView()
        divider.backgroundColor = .white.withAlphaComponent(0.24)
        addSubview(divider)
        divider.snp.makeConstraints { $0.centerX.equalToSuperview().offset(-7); $0.bottom.equalToSuperview().inset(26); $0.width.equalTo(1); $0.height.equalTo(31) }
        for (title, amount) in [(annual ? "总收入" : "收入", income), (annual ? "盈余" : "结余", balance)] {
            amount.fitAmount(18)
            let stack = UIStackView([UILabel(title, size: 13, color: .white.withAlphaComponent(0.84)), amount], spacing: 4)
            addSubview(stack)
            stack.snp.makeConstraints {
                $0.bottom.equalToSuperview().inset(22)
                if amount === income { $0.leading.equalTo(selector); $0.trailing.equalTo(divider.snp.leading).offset(-8) }
                else { $0.leading.equalTo(divider.snp.trailing).offset(21); $0.trailing.equalToSuperview().inset(14) }
            }
        }
    }
    required init?(coder: NSCoder) { fatalError("Use init()") }

    @objc private func swiped(_ gesture: UISwipeGestureRecognizer) {
        onShift?(gesture.direction == .left ? 1 : -1)
    }

    func update(date: Date, totals: LedgerTotals?) {
        let calendar = Calendar.ledger
        let year = "\(calendar.component(.year, from: date)) 年"
        today.isHidden = calendar.isDate(date, equalTo: Date(), toGranularity: period == .year ? .year : .month)
        selector.setTitle(period == .year ? year : "\(year) \(calendar.component(.month, from: date)) 月", for: .normal)
        guard let totals else {
            expense.text = "—"
            income.text = "—"
            balance.text = "—"
            return
        }
        let balanceCents = totals.balance
        expense.text = Money.string(totals.expense)
        expenseButton.accessibilityValue = Money.string(totals.expense) + "元"
        income.text = "¥" + Money.string(totals.income)
        balance.text = (balanceCents < 0 ? "−¥" : "¥") + Money.string(abs(balanceCents))
    }
}

final class DayHeader: UIView {
    init(title: String, totals: LedgerTotals, width: CGFloat) {
        super.init(frame: .zero)
        let date = UILabel(title, size: 14, weight: .semibold)
        let amounts = TotalsView()
        amounts.update(totals)
        let requiredWidth = date.intrinsicContentSize.width + amounts.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width
        let inline = requiredWidth + 44 + 12 <= width
        let stack = UIStackView([date, amounts], axis: inline ? .horizontal : .vertical, spacing: inline ? 12 : 5)
        stack.alignment = inline ? .center : .leading
        if inline {
            date.setContentHuggingPriority(.defaultLow, for: .horizontal)
            amounts.setContentHuggingPriority(.required, for: .horizontal)
            stack.insertArrangedSubview(UIView(), at: 1)
            stack.setCustomSpacing(0, after: date)
        }
        addSubview(stack)
        stack.snp.makeConstraints {
            $0.horizontalEdges.equalToSuperview().inset(22)
            $0.verticalEdges.equalToSuperview().inset(inline ? 15 : 12)
        }
        amounts.snp.makeConstraints { $0.width.lessThanOrEqualTo(stack) }
    }
    required init?(coder: NSCoder) { fatalError("Use init(title:totals:width:)") }
}

final class EmptyMonth: UIView {
    private let art = EmptyReceipt()

    init(help: @escaping () -> Void) {
        super.init(frame: .zero)
        art.backgroundColor = .clear
        art.snp.makeConstraints { $0.width.equalTo(150); $0.height.equalTo(116).priority(999) }
        let button = UIButton(type: .system)
        button.setTitle("  如何用图片记账  ›", for: .normal)
        button.setImage(UIImage(systemName: "questionmark.circle", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13)), for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
        button.addAction(UIAction { _ in help() }, for: .touchUpInside)
        let stack = UIStackView([art, UILabel("这个月还没有账单", size: 17, weight: .semibold),
                                 UILabel("从相册选图，或点「手动记」添加账单", size: 15, color: .secondaryLabel), button], spacing: 9)
        stack.alignment = .center
        addSubview(stack)
        stack.snp.makeConstraints { $0.edges.equalToSuperview().inset(UIEdgeInsets(top: 28, left: 0, bottom: 20, right: 0)) }
    }
    func fit(availableHeight: CGFloat) {
        art.isHidden = availableHeight < 250
    }

    required init?(coder: NSCoder) { fatalError("Use init(help:)") }
}

final class LedgerCell: UITableViewCell {
    private let icon = UIImageView()
    private let name = UILabel("", size: 16, weight: .medium)
    private let detail = UILabel("", size: 12, color: .secondaryLabel)
    private let amount = UILabel("", size: 18)
    private let circle = UIView()
    private let card = UIView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        selectionStyle = .none
        card.backgroundColor = .paper
        card.layer.cornerRadius = 18
        card.layer.cornerCurve = .continuous
        contentView.addSubview(card)
        card.snp.makeConstraints { $0.verticalEdges.equalToSuperview(); $0.horizontalEdges.equalToSuperview().inset(20) }
        circle.layer.cornerRadius = 21
        circle.addSubview(icon)
        icon.contentMode = .scaleAspectFit
        icon.snp.makeConstraints { $0.center.equalToSuperview(); $0.size.equalTo(20) }
        circle.snp.makeConstraints { $0.size.equalTo(42) }
        let labels = UIStackView([name, detail], spacing: 6)
        amount.fitAmount(18)
        amount.textAlignment = .right
        amount.setContentCompressionResistancePriority(UILayoutPriority(755), for: .horizontal)
        let stack = UIStackView([circle, labels, amount], axis: .horizontal, spacing: 12)
        stack.alignment = .center
        card.addSubview(stack)
        stack.snp.makeConstraints { $0.horizontalEdges.equalToSuperview().inset(14); $0.centerY.equalToSuperview() }
        amount.snp.makeConstraints { $0.width.lessThanOrEqualTo(card).multipliedBy(0.48) }
    }
    required init?(coder: NSCoder) { fatalError("Use init(style:reuseIdentifier:)") }

    func update(_ entry: LedgerEntry, first: Bool, last: Bool, showDate: Bool = false) {
        var corners: CACornerMask = []
        if first { corners.formUnion([.layerMinXMinYCorner, .layerMaxXMinYCorner]) }
        if last { corners.formUnion([.layerMinXMaxYCorner, .layerMaxXMaxYCorner]) }
        card.layer.maskedCorners = corners
        let tint = entry.category.color
        circle.backgroundColor = tint.withAlphaComponent(0.12)
        icon.image = UIImage(systemName: entry.category.symbol)
        icon.tintColor = tint
        name.text = entry.title
        let format = Date.FormatStyle.dateTime.locale(Locale(identifier: "zh_CN")).hour().minute()
        let time = entry.date.formatted(showDate ? format.year().month().day() : format)
        let subtitle = [entry.merchant.isEmpty ? "" : entry.category.rawValue, entry.note].filter { !$0.isEmpty }
        detail.numberOfLines = showDate ? 2 : 1
        detail.text = [time, subtitle.joined(separator: "  ·  ")].filter { !$0.isEmpty }
            .joined(separator: showDate ? "\n" : "  ·  ")
        amount.text = entry.signedAmount
        amount.textColor = entry.direction == .income ? .action : .ink
    }
}

extension Category {
    var color: UIColor {
        switch self {
        case .dining: return UIColor(rgb: 0xE58B39)
        case .shopping: return UIColor(rgb: 0xCF617D)
        case .transit: return UIColor(rgb: 0x509BE0)
        case .daily: return UIColor(rgb: 0x20A78B)
        case .leisure: return UIColor(rgb: 0x9473D4)
        case .health: return UIColor(rgb: 0xDC6353)
        case .education: return UIColor(rgb: 0x6679D5)
        case .lodging: return UIColor(rgb: 0xAA6D4A)
        case .transfer: return UIColor(rgb: 0x26976D)
        case .redPacket: return UIColor(rgb: 0xE95A42)
        case .salary: return UIColor(rgb: 0x83B347)
        case .refund: return UIColor(rgb: 0x39B3BD)
        case .other: return UIColor(rgb: 0x82948C)
        }
    }
}

extension UIViewController {
    /// Capture the row itself because a refresh may change its index while the actions are visible.
    func ledgerActions(for source: LedgerEntry, store: LedgerStore = .shared,
                       onDeleted: (() -> Void)? = nil,
                       onSaved: @escaping (LedgerEntry) -> Void) -> UISwipeActionsConfiguration {
        let action = UIContextualAction(style: .normal, title: "再记一笔") { [weak self] _, _, finish in
            guard let self, self.presentedViewController == nil else { finish(false); return }
            finish(true)
            self.view.endEditing(true)
            let editor = EntryEditor(entry: source.repeated(), store: store, onCancel: { [weak self] in
                self?.dismiss(animated: true)
            }, onSaved: { [weak self] entry in
                self?.dismiss(animated: true) { [weak self] in self?.confirmRepeat(entry) }
                onSaved(entry)
            })
            self.presentFullScreen(UINavigationController(rootViewController: editor))
        }
        action.backgroundColor = .pine
        var buttons = [action]
        if let onDeleted {
            let delete = UIContextualAction(style: .destructive, title: "删除") { [weak self] _, _, finish in
                // The row must stay in place until both confirmation and the database write succeed.
                finish(false)
                guard let self, self.presentedViewController == nil else { return }
                self.presentDeletionPrompt(for: source) { [weak self] in
                    guard let self else { return }
                    self.view.isUserInteractionEnabled = false
                    Task {
                        defer { self.view.isUserInteractionEnabled = true }
                        do {
                            try await store.delete(source.id)
                            onDeleted()
                        } catch { self.showError(error) }
                    }
                }
            }
            buttons.insert(delete, at: 0)
        }
        let actions = UISwipeActionsConfiguration(actions: buttons)
        actions.performsFirstActionWithFullSwipe = false
        return actions
    }

    // A new bill may be outside the active search or report. Home has its own receipt notice.
    private func confirmRepeat(_ entry: LedgerEntry) {
        guard let container = navigationController?.view else { return }
        let day = entry.date.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).year().month().day())
        let message = "已记入 \(day)  \(entry.signedAmount)"
        let label = UILabel(message, size: 15, weight: .medium, color: .white)
        label.backgroundColor = .pine
        label.layer.cornerRadius = 16
        label.clipsToBounds = true
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.accessibilityIdentifier = "repeatConfirmation"
        container.addSubview(label)
        label.snp.makeConstraints {
            $0.centerX.equalToSuperview()
            $0.width.equalTo(330).priority(999)
            $0.width.lessThanOrEqualTo(container.safeAreaLayoutGuide).offset(-40)
            $0.height.equalTo(48)
            $0.bottom.equalTo(container.safeAreaLayoutGuide).inset(14)
        }
        UIAccessibility.post(notification: .announcement, argument: message)
        UIView.animate(withDuration: 0.2, delay: 2.5, options: [], animations: {
            label.alpha = 0
        }, completion: { _ in label.removeFromSuperview() })
    }
}

extension UITableView {
    func reloadLedger(resetPosition: Bool = false) {
        let previous = resetPosition ? 0 : contentOffset.y
        reloadData()
        guard !isTracking, !isDecelerating else { return }
        // Let UIKit resolve estimated day headers before restoring the reading position.
        layoutIfNeeded()
        let bottom = contentSize.height - bounds.height + adjustedContentInset.bottom
        let offset = max(-adjustedContentInset.top, min(previous, bottom))
        setContentOffset(CGPoint(x: 0, y: offset), animated: false)
    }
}
