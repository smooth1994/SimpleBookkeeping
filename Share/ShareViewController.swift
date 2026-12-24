import SnapKit
import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    private let progress = ScanProgress()
    private var started = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .canvas
        view.tintColor = .action
        view.addSubview(progress)
        progress.snp.makeConstraints { $0.edges.equalToSuperview() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started else { return }
        started = true
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let provider = items.flatMap { $0.attachments ?? [] }.first {
            $0.hasItemConformingToTypeIdentifier(UTType.image.identifier)
        }
        Task { [self] in
            defer { progress.removeFromSuperview() }
            do {
                guard let provider else { throw LedgerError.unreadableImage }
                let data = try await ReceiptScanner.imageData(from: provider)
                let result = try await ReceiptScanner.importImage(data) { [weak progress] part, total in
                    Task { @MainActor in progress?.setTileProgress(part, total: total) }
                }
                switch result {
                case .batch(let batch):
                    let controller = BatchReviewController(batch: batch, onCancel: { [weak self] in
                        self?.finish()
                    }, onSaved: { [weak self] _ in self?.finish() })
                    embed(UINavigationController(rootViewController: controller))
                case .review(let review): showEditor(review.entry, review: review)
                case .duplicate(let entry): summary(entry, duplicate: true)
                case .recorded(let entry): summary(entry, duplicate: false)
                }
            } catch { showError(error) { [weak self] in self?.finish() } }
        }
    }

    private func summary(_ entry: LedgerEntry, duplicate: Bool) {
        let icon = UIImageView(image: UIImage(systemName: duplicate ? "doc.on.doc" : "checkmark.circle.fill"))
        icon.tintColor = .action
        icon.contentMode = .scaleAspectFit
        icon.snp.makeConstraints { $0.height.equalTo(48) }
        let title = UILabel(duplicate ? "这张图片已经记过了" : "已自动记入「\(Bundle.ledgerDisplayName)」", size: 21, weight: .bold)
        let value = UILabel(entry.signedAmount, size: 42)
        value.fitAmount(42, weight: .bold)
        let date = entry.date.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).year().month().day().hour().minute())
        let detail = UILabel(entry.title + " · " + date, size: 15, color: .secondaryLabel, lines: 2)
        [title, value, detail].forEach { $0.textAlignment = .center }
        let done = UIButton.ledger("完成") { [weak self] in self?.finish() }
        let edit = UIButton(type: .system)
        edit.setTitle("修改账单", for: .normal)
        edit.addAction(UIAction { [weak self] _ in self?.showEditor(entry, review: nil) }, for: .touchUpInside)
        let stack = UIStackView([icon, title, value, detail, done, edit], spacing: 18)
        view.addSubview(stack)
        stack.snp.makeConstraints {
            $0.center.equalToSuperview()
            $0.width.equalToSuperview().offset(-48).priority(999)
            $0.width.lessThanOrEqualTo(420)
        }
    }

    private func showEditor(_ entry: LedgerEntry, review: Review?) {
        let editor = EntryEditor(entry: entry, editing: review == nil, review: review, onCancel: { [weak self] in
            if review == nil { self?.dismiss(animated: true) } else { self?.finish() }
        }, onSaved: { [weak self] _ in self?.finish() })
        let navigation = UINavigationController(rootViewController: editor)
        if review == nil {
            presentFullScreen(navigation)
        } else {
            embed(navigation)
        }
    }

    private func embed(_ navigation: UINavigationController) {
        addChild(navigation)
        view.addSubview(navigation.view)
        navigation.view.snp.makeConstraints { $0.edges.equalToSuperview() }
        navigation.didMove(toParent: self)
    }

    private func finish() { extensionContext?.completeRequest(returningItems: nil) }
}
