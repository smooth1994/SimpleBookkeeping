import SnapKit
import UIKit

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
    func showError(_ error: Error, completion: (() -> Void)? = nil) {
        let message = (error as? LedgerError)?.localizedDescription ?? LedgerError.storage.localizedDescription
        let alert = UIAlertController(title: "SimpleBookkeeping", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "知道了", style: .default) { _ in completion?() })
        present(alert, animated: true)
    }
}

final class ScanProgress: UIView {
    init() {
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
        let stack = UIStackView([spinner, UILabel("正在识别账单…", size: 17, weight: .semibold),
                                 UILabel("在本机处理，不上传图片", size: 13, color: .secondaryLabel)], spacing: 15)
        stack.alignment = .center
        card.addSubview(stack)
        stack.snp.makeConstraints { $0.edges.equalToSuperview().inset(30) }
        accessibilityViewIsModal = true
    }
    required init?(coder: NSCoder) { fatalError("Use init()") }
}
