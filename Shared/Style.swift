import SnapKit
import UIKit

extension Bundle {
    static var ledgerDisplayName: String {
        main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "简记账"
    }
}

extension UIColor {
    convenience init(rgb: Int) {
        self.init(red: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                  blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    static let pine = UIColor(rgb: 0x0F5042)
    static let action = UIColor { UIColor(rgb: $0.userInterfaceStyle == .dark ? 0x72DCB6 : 0x096149) }
    static let canvas = UIColor { UIColor(rgb: $0.userInterfaceStyle == .dark ? 0x111917 : 0xF7F8F4) }
    static let paper = UIColor { UIColor(rgb: $0.userInterfaceStyle == .dark ? 0x202B27 : 0xFFFFFF) }
    static let ink = UIColor { UIColor(rgb: $0.userInterfaceStyle == .dark ? 0xFFFFFF : 0x182D26) }
    static let apricot = UIColor(rgb: 0xFFC668)
}

extension UIFont {
    static func rounded(_ size: CGFloat, weight: UIFont.Weight = .semibold) -> UIFont {
        let font = UIFont.systemFont(ofSize: size, weight: weight)
        return UIFont(descriptor: font.fontDescriptor.withDesign(.rounded) ?? font.fontDescriptor, size: size)
    }
}

extension UILabel {
    convenience init(_ text: String, size: CGFloat, weight: UIFont.Weight = .regular, color: UIColor = .ink, lines: Int = 1) {
        self.init()
        self.text = text
        textColor = color
        font = .systemFont(ofSize: size, weight: weight)
        numberOfLines = lines
    }

    func fitAmount(_ size: CGFloat, weight: UIFont.Weight = .semibold) {
        font = .rounded(size, weight: weight)
        adjustsFontSizeToFitWidth = true
        minimumScaleFactor = 0.45
    }
}

extension UIStackView {
    convenience init(_ views: [UIView], axis: NSLayoutConstraint.Axis = .vertical, spacing: CGFloat = 0) {
        self.init(arrangedSubviews: views)
        self.axis = axis
        self.spacing = spacing
    }
}

extension UIButton {
    static func ledger(_ title: String, icon: String? = nil, primary: Bool = true, action: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.filled()
        config.baseBackgroundColor = primary ? .pine : UIColor.action.withAlphaComponent(0.10)
        config.baseForegroundColor = primary ? .white : .action
        config.background.cornerRadius = 18
        config.cornerStyle = .fixed
        config.title = title
        config.image = icon.flatMap { UIImage(systemName: $0) }
        config.imagePadding = 7
        config.titleLineBreakMode = .byClipping
        config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 9, bottom: 8, trailing: 9)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { input in
            var output = input
            output.font = .systemFont(ofSize: 17, weight: .semibold)
            return output
        }
        let button = UIButton(configuration: config, primaryAction: UIAction { _ in action() })
        button.titleLabel?.adjustsFontSizeToFitWidth = true
        button.titleLabel?.minimumScaleFactor = 0.7
        button.snp.makeConstraints { $0.height.equalTo(56) }
        return button
    }

    static func symbol(_ name: String, label: String, size: CGFloat = 19, color: UIColor = .action,
                       action: @escaping () -> Void) -> UIButton {
        let button = UIButton(type: .system)
        let style = UIImage.SymbolConfiguration(pointSize: size, weight: .medium)
        button.setImage(UIImage(systemName: name, withConfiguration: style), for: .normal)
        button.tintColor = color
        button.accessibilityLabel = label
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        button.snp.makeConstraints { $0.size.equalTo(44) }
        return button
    }
}

extension UIViewController {
    func presentFullScreen(_ controller: UIViewController, animated: Bool = true, completion: (() -> Void)? = nil) {
        controller.modalPresentationStyle = .fullScreen
        present(controller, animated: animated, completion: completion)
    }

    func showError(_ error: Error, completion: (() -> Void)? = nil) {
        let message = (error as? LedgerError)?.localizedDescription ?? LedgerError.storage.localizedDescription
        let alert = UIAlertController(title: Bundle.ledgerDisplayName, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "知道了", style: .default) { _ in completion?() })
        presentFullScreen(alert)
    }
}

final class ScanProgress: UIView {
    private let status = UILabel("正在识别账单…", size: 17, weight: .semibold)
    var onCancel: (() -> Void)?

    func setProgress(_ current: Int, total: Int) {
        status.text = "正在识别第 \(current) / \(total) 张"
    }

    func setTileProgress(_ part: Int, total: Int) {
        status.text = "正在识别长图  \(part) / \(total)"
    }

    init(cancellable: Bool = false) {
        super.init(frame: .zero)
        backgroundColor = UIColor.black.withAlphaComponent(0.18)
        let card = UIView()
        card.backgroundColor = .paper
        card.layer.cornerRadius = 22
        addSubview(card)
        card.snp.makeConstraints { $0.center.equalToSuperview() }
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.color = .action
        spinner.startAnimating()
        let stack = UIStackView([spinner, status,
                                 UILabel("在本机处理，不上传图片", size: 13, color: .secondaryLabel)], spacing: 15)
        if cancellable {
            let cancel = UIButton(type: .system)
            cancel.setTitle("取消识别", for: .normal)
            cancel.addAction(UIAction { [weak self] _ in self?.onCancel?() }, for: .touchUpInside)
            stack.addArrangedSubview(cancel)
        }
        stack.alignment = .center
        card.addSubview(stack)
        stack.snp.makeConstraints { $0.edges.equalToSuperview().inset(30) }
        accessibilityViewIsModal = true
    }
    required init?(coder: NSCoder) { fatalError("Use init()") }
}

final class TotalsView: UIStackView {
    private let expense = UILabel("", size: 14)
    private let income = UILabel("", size: 14, color: .action)

    init() {
        super.init(frame: .zero)
        spacing = 18
        for (title, amount) in [("支出", expense), ("收入", income)] {
            let label = UILabel(title, size: 13, color: .secondaryLabel)
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
            amount.fitAmount(14)
            amount.textAlignment = .right
            let pair = UIStackView([label, amount], axis: .horizontal, spacing: 5)
            pair.alignment = .firstBaseline
            addArrangedSubview(pair)
        }
        distribution = .fillProportionally
    }
    required init(coder: NSCoder) { fatalError("Use init()") }

    func update(_ totals: LedgerTotals) {
        expense.text = "¥" + Money.string(totals.expense)
        income.text = "¥" + Money.string(totals.income)
    }
}
