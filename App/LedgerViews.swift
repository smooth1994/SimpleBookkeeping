import SnapKit
import UIKit

final class MonthCard: UIView {
    var onChoose: (() -> Void)?
    var onShift: ((Int) -> Void)?
    private let month = UIButton(type: .system)
    private let expense = UILabel("0.00", size: 43, color: .white)
    private let income = UILabel("¥0.00", size: 18, color: .white)
    private let balance = UILabel("¥0.00", size: 18, color: .white)

    init() {
        super.init(frame: .zero)
        let landscape = Landscape()
        landscape.contentMode = .redraw
        landscape.layer.cornerRadius = 25
        landscape.layer.cornerCurve = .continuous
        landscape.clipsToBounds = true
        addSubview(landscape)
        landscape.snp.makeConstraints { $0.edges.equalToSuperview() }
        snp.makeConstraints { $0.height.equalTo(221) }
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
        month.configuration = config
        month.addAction(UIAction { [weak self] _ in self?.onChoose?() }, for: .touchUpInside)
        addSubview(month)
        month.snp.makeConstraints { $0.top.equalToSuperview().inset(17); $0.leading.equalToSuperview().inset(22); $0.height.equalTo(33) }
        let next = UIButton.symbol("chevron.right", label: "下个月", size: 14, color: .white) { [weak self] in self?.onShift?(1) }
        let previous = UIButton.symbol("chevron.left", label: "上个月", size: 14, color: .white) { [weak self] in self?.onShift?(-1) }
        addSubview(next); addSubview(previous)
        next.snp.makeConstraints { $0.trailing.equalToSuperview().inset(14); $0.centerY.equalTo(month) }
        previous.snp.makeConstraints { $0.trailing.equalTo(next.snp.leading); $0.centerY.equalTo(month) }
        let label = UILabel("月支出（元）", size: 15, color: .white.withAlphaComponent(0.85))
        addSubview(label)
        label.snp.makeConstraints { $0.top.equalToSuperview().inset(68); $0.leading.equalTo(month) }
        expense.fitAmount(43, weight: .bold)
        addSubview(expense)
        expense.snp.makeConstraints {
            $0.top.equalTo(label.snp.bottom).offset(1); $0.leading.equalTo(month); $0.trailing.equalToSuperview().inset(47)
        }
        let divider = UIView()
        divider.backgroundColor = .white.withAlphaComponent(0.24)
        addSubview(divider)
        divider.snp.makeConstraints { $0.centerX.equalToSuperview().offset(-7); $0.bottom.equalToSuperview().inset(26); $0.width.equalTo(1); $0.height.equalTo(31) }
        for (title, amount) in [("收入", income), ("结余", balance)] {
            amount.fitAmount(18)
            let stack = UIStackView([UILabel(title, size: 13, color: .white.withAlphaComponent(0.84)), amount], spacing: 4)
            addSubview(stack)
            stack.snp.makeConstraints {
                $0.bottom.equalToSuperview().inset(22)
                if amount === income { $0.leading.equalTo(month); $0.trailing.equalTo(divider.snp.leading).offset(-8) }
                else { $0.leading.equalTo(divider.snp.trailing).offset(21); $0.trailing.equalToSuperview().inset(14) }
            }
        }
    }
    required init?(coder: NSCoder) { fatalError("Use init()") }

    func update(date: Date, entries: [LedgerEntry]) {
        let calendar = Calendar.ledger
        month.setTitle("\(calendar.component(.year, from: date)) 年 \(calendar.component(.month, from: date)) 月", for: .normal)
        let out = entries.filter { $0.direction == .expense }.reduce(Int64(0)) { $0 + $1.cents }
        let received = entries.filter { $0.direction == .income }.reduce(Int64(0)) { $0 + $1.cents }
        expense.text = Money.string(out)
        income.text = "¥" + Money.string(received)
        balance.text = (received < out ? "−¥" : "¥") + Money.string(abs(received - out))
    }
}

final class EmptyMonth: UIView {
    init(help: @escaping () -> Void) {
        super.init(frame: .zero)
        let art = EmptyReceipt()
        art.backgroundColor = .clear
        art.snp.makeConstraints { $0.width.equalTo(150); $0.height.equalTo(116) }
        let button = UIButton(type: .system)
        button.setTitle("  也可以从其他 App 分享图片  ›", for: .normal)
        button.setImage(UIImage(systemName: "square.and.arrow.up", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13)), for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
        button.addAction(UIAction { _ in help() }, for: .touchUpInside)
        let stack = UIStackView([art, UILabel("这个月还没有账单", size: 17, weight: .semibold),
                                 UILabel("选一张支付截图，自动记下这一笔", size: 15, color: .secondaryLabel), button], spacing: 9)
        stack.alignment = .center
        addSubview(stack)
        stack.snp.makeConstraints { $0.edges.equalToSuperview().inset(UIEdgeInsets(top: 28, left: 0, bottom: 20, right: 0)) }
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

    func update(_ entry: LedgerEntry, first: Bool, last: Bool) {
        var corners: CACornerMask = []
        if first { corners.formUnion([.layerMinXMinYCorner, .layerMaxXMinYCorner]) }
        if last { corners.formUnion([.layerMinXMaxYCorner, .layerMaxXMaxYCorner]) }
        card.layer.maskedCorners = corners
        let tint: UIColor
        switch entry.category {
        case .dining: tint = UIColor(rgb: 0xD87629)
        case .shopping: tint = UIColor(rgb: 0xC25769)
        case .transit, .daily: tint = UIColor(rgb: 0x4780BC)
        case .leisure, .health: tint = .systemPurple
        default: tint = .action
        }
        circle.backgroundColor = tint.withAlphaComponent(0.12)
        icon.image = UIImage(systemName: entry.category.symbol)
        icon.tintColor = tint
        name.text = entry.title
        let time = entry.date.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).hour().minute())
        detail.text = [time, entry.merchant.isEmpty ? "" : entry.category.rawValue, entry.note].filter { !$0.isEmpty }.joined(separator: "  ·  ")
        amount.text = entry.signedAmount
        amount.textColor = entry.direction == .income ? .action : .ink
    }
}
