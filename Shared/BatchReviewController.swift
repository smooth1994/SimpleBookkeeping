import SnapKit
import UIKit

/// Both import paths keep edits in memory until the user confirms the selection.
final class BatchReviewController: UIViewController {
    private var batch: BatchReview
    private let onCancel: () -> Void
    private let onSaved: ([LedgerEntry]) -> Void
    private var groups: [UIStackView] = []
    private let totals = TotalsView()
    private lazy var save = UIButton.ledger("") { [weak self] in self?.saveSelection() }

    init(batch: BatchReview, onCancel: @escaping () -> Void, onSaved: @escaping ([LedgerEntry]) -> Void) {
        self.batch = batch
        self.onCancel = onCancel
        self.onSaved = onSaved
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("Use init(batch:onCancel:onSaved:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = batch.items.count == 1 ? "核对账单" : "核对多笔账单"
        view.backgroundColor = .canvas
        view.tintColor = .action
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "取消", style: .plain, target: self, action: #selector(cancel))
        if batch.photos.count == 1 {
            navigationItem.rightBarButtonItem = UIBarButtonItem(title: "查看原图", style: .plain, target: self, action: #selector(preview))
        }
        let footer = UIStackView([totals, save], spacing: 12)
        footer.alignment = .center
        view.addSubview(footer)
        footer.snp.makeConstraints {
            $0.horizontalEdges.equalTo(view.safeAreaLayoutGuide).inset(20)
            $0.bottom.equalTo(view.safeAreaLayoutGuide).inset(12)
        }
        totals.snp.makeConstraints { $0.width.lessThanOrEqualTo(footer) }
        save.snp.makeConstraints { $0.width.equalTo(footer) }

        let scroll = UIScrollView()
        view.addSubview(scroll)
        scroll.snp.makeConstraints {
            $0.top.horizontalEdges.equalTo(view.safeAreaLayoutGuide)
            $0.bottom.equalTo(footer.snp.top).offset(-16)
        }
        let pending = batch.items.filter { !$0.selected && !$0.recorded }.count
        let tip = batch.items.allSatisfy(\.recorded) ? "识别出的账单已全部记过。" :
            "共识别 \(batch.items.count) 笔" + (pending > 0 ? "，\(pending) 笔待核对" : "") + "。轻点明细可修改。"
        let header = UILabel(tip, size: 14, color: .secondaryLabel, lines: 0)
        let stack = UIStackView([header], spacing: 14)
        scroll.addSubview(stack)
        stack.snp.makeConstraints {
            $0.edges.equalTo(scroll.contentLayoutGuide).inset(16)
            $0.width.equalTo(scroll.frameLayoutGuide).offset(-32)
        }
        for (section, photo) in batch.photos.enumerated() {
            let rows = UIStackView([], spacing: 10)
            groups.append(rows)
            if batch.photos.count > 1 { stack.addArrangedSubview(photoHeader(section)) }
            if let message = photo.message {
                rows.addArrangedSubview(UILabel(message, size: 14, color: .secondaryLabel, lines: 0))
            }
            for index in photo.items.indices { rows.addArrangedSubview(makeRow(section, index)) }
            stack.addArrangedSubview(rows)
        }
        updateSelection()
    }

    private func photoHeader(_ section: Int) -> UIView {
        let photo = batch.photos[section]
        let label = UILabel("第 \(section + 1) 张", size: 16, weight: .semibold)
        let header = UIStackView([label], axis: .horizontal, spacing: 8)
        header.alignment = .center
        if photo.imageData != nil {
            let button = UIButton(type: .system)
            button.setTitle("查看原图", for: .normal)
            button.accessibilityLabel = "查看第 \(section + 1) 张原图"
            button.addAction(UIAction { [weak self] _ in self?.showPhoto(section) }, for: .touchUpInside)
            button.setContentHuggingPriority(.required, for: .horizontal)
            header.addArrangedSubview(button)
        }
        return header
    }

    private func makeRow(_ section: Int, _ index: Int) -> UIView {
        let item = batch.photos[section].items[index]
        let entry = item.entry
        let check = UIButton(type: .custom)
        check.snp.makeConstraints { $0.size.equalTo(44) }
        check.tintColor = item.recorded ? .secondaryLabel : .action
        check.accessibilityLabel = entry.title
        check.isEnabled = !item.recorded && entry.cents > 0
        let style = UIImage.SymbolConfiguration(pointSize: 22, weight: .medium)
        let symbol = item.recorded ? "checkmark.seal.fill" : "circle"
        check.setImage(UIImage(systemName: symbol, withConfiguration: style), for: .normal)
        check.setImage(UIImage(systemName: "checkmark.circle.fill", withConfiguration: style), for: .selected)
        check.isSelected = item.selected
        check.addAction(UIAction { [weak self, weak check] _ in
            guard let self else { return }
            self.batch.photos[section].items[index].selected.toggle()
            check?.isSelected = self.batch.photos[section].items[index].selected
            self.updateSelection()
        }, for: .touchUpInside)
        let name = UILabel(entry.title, size: 16, weight: .medium)
        let amount = UILabel(entry.signedAmount, size: 17, color: entry.direction == .income ? .action : .ink)
        if entry.cents == 0 { amount.text = "填写金额" }
        amount.fitAmount(17)
        amount.textAlignment = .right
        amount.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
        let top = UIStackView([name, amount], axis: .horizontal, spacing: 8)
        amount.snp.makeConstraints { $0.width.lessThanOrEqualTo(top).multipliedBy(0.56) }
        let date = entry.date.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).year().month().day().hour().minute())
        let detail = UILabel(date + "  ·  " + entry.category.rawValue, size: 13, color: .secondaryLabel, lines: 0)
        let info = UIStackView([top, detail], spacing: 6)
        if let reason = item.reason {
            info.addArrangedSubview(UILabel(reason, size: 13, weight: .medium,
                                            color: item.recorded ? .secondaryLabel : .systemOrange, lines: 0))
        }
        let edit = UIControl()
        edit.addSubview(info)
        info.isUserInteractionEnabled = false
        info.snp.makeConstraints { $0.horizontalEdges.equalToSuperview(); $0.verticalEdges.equalToSuperview().inset(16) }
        edit.isAccessibilityElement = true
        edit.accessibilityLabel = [entry.title, entry.signedAmount, detail.text, item.reason].compactMap { $0 }.joined(separator: "，")
        edit.accessibilityTraits = item.recorded ? .staticText : .button
        edit.isEnabled = !item.recorded
        edit.addAction(UIAction { [weak self] _ in self?.editRow(section, index) }, for: .touchUpInside)
        let row = UIStackView([check, edit], axis: .horizontal, spacing: 4)
        row.alignment = .center
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 14)
        row.backgroundColor = .paper
        row.layer.cornerRadius = 16
        return row
    }

    private var selection: [LedgerEntry] { batch.items.filter(\.selected).map(\.entry) }

    private func updateSelection() {
        let chosen = selection
        totals.update(LedgerTotals(chosen))
        let complete = batch.items.allSatisfy(\.recorded)
        totals.isHidden = complete
        save.configuration?.title = complete ? "完成" : "保存 \(chosen.count) 笔"
        save.isEnabled = complete || !chosen.isEmpty
    }

    private func editRow(_ section: Int, _ index: Int) {
        let item = batch.photos[section].items[index]
        let review = Review(entry: item.entry, reason: item.reason ?? "修改后，返回列表一起保存。", preview: batch.photos[section].preview)
        let editor = EntryEditor(entry: item.entry, draftOnly: true, review: review, onCancel: { [weak self] in
            self?.navigationController?.popViewController(animated: true)
        }, onSaved: { [weak self] entry in
            guard let self else { return }
            self.batch.photos[section].items[index] = BatchItem(entry: entry, reason: nil, recorded: false, selected: true)
            self.groups[section].arrangedSubviews[index].removeFromSuperview()
            self.groups[section].insertArrangedSubview(self.makeRow(section, index), at: index)
            self.updateSelection()
            self.navigationController?.popViewController(animated: true)
        })
        navigationController?.pushViewController(editor, animated: true)
    }

    @objc private func cancel() { onCancel() }
    @objc private func preview() { showPhoto(0) }

    private func showPhoto(_ section: Int) {
        guard let image = batch.photos[section].preview else { return }
        presentFullScreen(UINavigationController(rootViewController: ImagePreview(image: image)))
    }

    private func saveSelection() {
        let chosen = selection
        guard !chosen.isEmpty else { onCancel(); return }
        navigationController?.isModalInPresentation = true
        navigationController?.view.isUserInteractionEnabled = false
        Task {
            defer {
                navigationController?.isModalInPresentation = false
                navigationController?.view.isUserInteractionEnabled = true
            }
            do {
                let saved = try await LedgerStore.shared.saveBatch(chosen)
                onSaved(saved)
            } catch { showError(error) }
        }
    }
}
