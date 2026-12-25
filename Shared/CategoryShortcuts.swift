import SnapKit
import UIKit

/// Keep the order stable while entering a series of bills, even after a save.
final class CategoryShortcuts: UIStackView {
    private var choices: [Direction: [Category]] = [:]
    private var direction: Direction = .expense
    private var selected: Category = .other
    private let buttons = (0..<4).map { _ in UIButton(type: .system) }
    private let more: UIButton
    var onSelect: ((Category) -> Void)?

    init(menu: UIButton, store: LedgerStore) {
        more = menu
        super.init(frame: .zero)
        distribution = .fillEqually
        spacing = 5
        for (index, button) in buttons.enumerated() {
            button.addAction(UIAction { [weak self] _ in
                guard let self, let category = self.choices[self.direction]?[index] else { return }
                self.onSelect?(category)
            }, for: .touchUpInside)
            addArrangedSubview(button)
        }
        addArrangedSubview(menu)
        snp.makeConstraints { $0.height.equalTo(60) }
        for kind in Direction.allCases {
            choices[kind] = Category.shortcuts(for: kind, recent: [])
            Task { [weak self] in
                guard let categories = try? await store.categoryShortcuts(for: kind), let self else { return }
                self.choices[kind] = categories
                if self.direction == kind { self.render() }
            }
        }
    }

    required init(coder: NSCoder) { fatalError("Use init(menu:store:)") }

    func update(direction: Direction, selected: Category) {
        self.direction = direction
        self.selected = selected
        render()
    }

    private func render() {
        guard let items = choices[direction] else { return }
        for (button, item) in zip(buttons, items) {
            button.accessibilityIdentifier = "quickCategory." + item.rawValue
            configure(button, title: item.rawValue, icon: item.symbol, active: item == selected)
        }
        let custom = !items.contains(selected)
        configure(more, title: custom ? selected.rawValue : "更多",
                  icon: "ellipsis.circle", active: custom)
        more.accessibilityLabel = "全部分类"
        more.accessibilityValue = selected.rawValue
    }

    private func configure(_ button: UIButton, title: String, icon: String, active: Bool) {
        var config = UIButton.Configuration.filled()
        config.title = title
        config.image = UIImage(systemName: icon, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17))
        config.imagePlacement = .top
        config.imagePadding = 5
        config.contentInsets = .init(top: 4, leading: 1, bottom: 4, trailing: 1)
        config.cornerStyle = .fixed
        config.background.cornerRadius = 13
        config.baseForegroundColor = active ? .white : .action
        config.baseBackgroundColor = active ? .pine : UIColor.action.withAlphaComponent(0.065)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { input in
            var text = input
            text.font = .systemFont(ofSize: 13, weight: active ? .semibold : .regular)
            return text
        }
        button.configuration = config
        button.accessibilityTraits = active ? [.selected, .button] : .button
    }
}
