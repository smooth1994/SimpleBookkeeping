import SnapKit
import UIKit
import UniformTypeIdentifiers

/// A child overlay keeps the current month visible while the drawer is open.
final class LedgerFiles: UIViewController, UIDocumentPickerDelegate {
    private let month: Date
    private let store: LedgerStore
    private let completed: (Date?, String) -> Void
    private let shade = UIButton(type: .custom)
    private let panel = UIView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var exportedFile: URL?

    init(month: Date = Date(), store: LedgerStore = .shared, completed: @escaping (Date?, String) -> Void) {
        self.month = month
        self.store = store
        self.completed = completed
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("Use init(store:completed:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityViewIsModal = true
        shade.backgroundColor = UIColor.black.withAlphaComponent(0.32)
        shade.accessibilityLabel = "关闭侧边栏"
        shade.addTarget(self, action: #selector(close), for: .touchUpInside)
        view.addSubview(shade)
        shade.snp.makeConstraints { $0.edges.equalToSuperview() }
        panel.backgroundColor = .canvas
        panel.layer.cornerRadius = 26
        panel.layer.cornerCurve = .continuous
        panel.layer.maskedCorners = [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        view.addSubview(panel)
        panel.snp.makeConstraints {
            $0.leading.verticalEdges.equalToSuperview()
            $0.width.equalToSuperview().multipliedBy(0.83).priority(999)
            $0.width.lessThanOrEqualTo(360)
        }
        let icon = UIImageView(image: UIImage(named: "Brand"))
        icon.layer.cornerRadius = 10
        icon.clipsToBounds = true
        icon.snp.makeConstraints { $0.size.equalTo(38) }
        let closeButton = UIButton.symbol("xmark", label: "关闭菜单", size: 16, color: .secondaryLabel) { [weak self] in self?.close() }
        let title = UIStackView([icon, UILabel(Bundle.ledgerDisplayName, size: 25, weight: .bold), closeButton],
                                axis: .horizontal, spacing: 10)
        title.alignment = .center
        panel.addSubview(title)
        title.snp.makeConstraints {
            $0.top.equalTo(panel.safeAreaLayoutGuide).offset(16)
            $0.leading.equalToSuperview().inset(22)
            $0.trailing.equalToSuperview().inset(12)
        }
        let annual = item("年度账单", detail: "查看全年收支、盈余和分类汇总", symbol: "chart.bar.fill") { [weak self] in
            guard let self, let host = self.parent else { return }
            let report = AnnualReportController(date: self.month, store: self.store) { [weak host] in
                (host as? LedgerHome)?.reload()
            }
            let navigation = UINavigationController(rootViewController: report)
            navigation.view.tintColor = .action
            self.close()
            host.presentFullScreen(navigation)
        }
        let export = item("导出数据", detail: "保存全部月份的 CSV 文件", symbol: "square.and.arrow.up") { [weak self] in
            self?.exportCSV()
        }
        let open = item("导入数据", detail: "微信账单（Excel）或 CSV 文件", symbol: "square.and.arrow.down") { [weak self] in
            self?.openStatement()
        }
        let body = UIStackView([annual, export, open], spacing: 12)
        panel.addSubview(body)
        body.snp.makeConstraints {
            $0.horizontalEdges.equalToSuperview().inset(18)
            $0.top.equalTo(title.snp.bottom).offset(32)
        }
        panel.addSubview(spinner)
        spinner.snp.makeConstraints { $0.centerX.equalToSuperview(); $0.top.equalTo(body.snp.bottom).offset(16) }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let versionLabel = UILabel("当前版本  \(version)", size: 14, color: .secondaryLabel)
        versionLabel.accessibilityIdentifier = "ledgerVersion"
        panel.addSubview(versionLabel)
        versionLabel.snp.makeConstraints {
            $0.centerX.equalToSuperview()
            $0.bottom.equalTo(panel.safeAreaLayoutGuide).inset(22)
        }
        let swipe = UISwipeGestureRecognizer(target: self, action: #selector(close))
        swipe.direction = .left
        panel.addGestureRecognizer(swipe)
    }

    private func item(_ title: String, detail: String, symbol: String, action: @escaping () -> Void) -> UIControl {
        let control = UIControl()
        control.backgroundColor = .paper
        control.layer.cornerRadius = 17
        control.isAccessibilityElement = true
        control.accessibilityTraits = .button
        control.accessibilityLabel = title
        control.accessibilityHint = detail
        control.addAction(UIAction { _ in action() }, for: .touchUpInside)
        let icon = UIImageView(image: UIImage(systemName: symbol))
        icon.tintColor = .action
        icon.contentMode = .scaleAspectFit
        icon.snp.makeConstraints { $0.size.equalTo(23) }
        let arrow = UIImageView(image: UIImage(systemName: "chevron.right"))
        arrow.tintColor = .tertiaryLabel
        arrow.contentMode = .scaleAspectFit
        arrow.snp.makeConstraints { $0.size.equalTo(13) }
        let labels = UIStackView([UILabel(title, size: 17, weight: .semibold),
                                  UILabel(detail, size: 12, color: .secondaryLabel, lines: 0)], spacing: 6)
        let row = UIStackView([icon, labels, arrow], axis: .horizontal, spacing: 12)
        row.alignment = .center
        row.isUserInteractionEnabled = false
        control.addSubview(row)
        row.snp.makeConstraints { $0.edges.equalToSuperview().inset(16) }
        return control
    }

    func open(in host: UIViewController) {
        host.addChild(self)
        host.view.addSubview(view)
        view.snp.makeConstraints { $0.edges.equalToSuperview() }
        didMove(toParent: host)
        host.view.layoutIfNeeded()
        shade.alpha = 0
        panel.transform = CGAffineTransform(translationX: -panel.bounds.width, y: 0)
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.26) {
            self.shade.alpha = 1
            self.panel.transform = .identity
        }
        UIAccessibility.post(notification: .screenChanged, argument: panel)
    }

    @objc private func close() {
        view.isUserInteractionEnabled = false
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.22, animations: {
            self.shade.alpha = 0
            self.panel.transform = CGAffineTransform(translationX: -self.panel.bounds.width, y: 0)
        }, completion: { _ in
            self.willMove(toParent: nil)
            self.view.removeFromSuperview()
            self.removeFromParent()
        })
    }

    private func busy(_ active: Bool) {
        panel.isUserInteractionEnabled = !active
        shade.isEnabled = !active
        if active { spinner.startAnimating() } else { spinner.stopAnimating() }
    }

    private func openStatement() {
        let xlsx = UTType(filenameExtension: "xlsx") ?? UTType(importedAs: "org.openxmlformats.spreadsheetml.sheet")
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.commaSeparatedText, xlsx], asCopy: true)
        picker.delegate = self
        parent?.presentFullScreen(picker)
    }

    private func exportCSV() {
        busy(true)
        Task {
            defer { busy(false) }
            do {
                let url = try await LedgerCSV.export(store: store)
                exportedFile = url
                let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
                picker.delegate = self
                parent?.presentFullScreen(picker)
            } catch { report(error) }
        }
    }

    private func cleanupExport() {
        if let url = exportedFile {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            exportedFile = nil
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { cleanupExport() }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        if exportedFile != nil {
            cleanupExport()
            if !urls.isEmpty {
                completed(nil, "已导出全部账单")
                close()
            }
            return
        }
        guard let url = urls.first else { return }
        // Wait for Files to finish dismissing before presenting another controller.
        if let transition = controller.transitionCoordinator, controller.isBeingDismissed {
            if !transition.animate(alongsideTransition: nil, completion: { [weak self] _ in self?.readStatement(url) }) {
                readStatement(url)
            }
        } else if controller.presentingViewController != nil {
            controller.dismiss(animated: true) { [weak self] in self?.readStatement(url) }
        } else {
            readStatement(url)
        }
    }

    private func readStatement(_ url: URL) {
        busy(true)
        Task {
            defer { busy(false) }
            do {
                let preview = try await LedgerCSV.read(url, store: store)
                let screen = CSVPreview(preview: preview, filename: url.lastPathComponent, store: store) { [weak self] saved in
                    guard let self else { return }
                    let skipped = preview.skipped + preview.entries.count - saved.count
                    let message = "已导入 \(saved.count) 笔" + (skipped > 0 ? "，跳过 \(skipped) 笔重复记录" : "")
                    self.completed(saved.map(\.date).max(), message)
                    self.close()
                }
                let navigation = UINavigationController(rootViewController: screen)
                navigation.view.tintColor = .action
                parent?.presentFullScreen(navigation)
            } catch { report(error) }
        }
    }

    private func report(_ error: Error) {
        let message = (error as? CSVFailure)?.message ?? "无法读写文件或账本，请检查文件及可用空间。"
        let alert = UIAlertController(title: "操作未完成", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "知道了", style: .default))
        parent?.presentFullScreen(alert)
    }
}

final class CSVPreview: UITableViewController {
    private let preview: CSVImport
    private let filename: String
    private let store: LedgerStore
    private let completed: ([LedgerEntry]) -> Void

    init(preview: CSVImport, filename: String, store: LedgerStore, completed: @escaping ([LedgerEntry]) -> Void) {
        self.preview = preview
        self.filename = filename
        self.store = store
        self.completed = completed
        super.init(style: .grouped)
    }
    required init?(coder: NSCoder) { fatalError("Use init(preview:filename:store:completed:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = preview.weChat == nil ? "导入数据" : "微信支付账单"
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "取消", style: .plain, target: self, action: #selector(cancel))
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "确认导入", style: .done, target: self, action: #selector(save))
        navigationItem.rightBarButtonItem?.isEnabled = !preview.entries.isEmpty
        tableView.backgroundColor = .canvas
        tableView.rowHeight = 82
        tableView.separatorStyle = .none
        tableView.register(LedgerCell.self, forCellReuseIdentifier: "entry")
        tableView.allowsSelection = false
        let totals = TotalsView()
        totals.update(LedgerTotals(preview.entries))
        let count = UILabel("待导入 \(preview.entries.count) 笔", size: 23, weight: .bold)
        let stack = UIStackView([UILabel(filename, size: 14, color: .secondaryLabel), count, totals], spacing: 10)
        if let statement = preview.weChat {
            let neutral = "中性交易 \(statement.neutralCount) 笔（¥\(Money.string(statement.neutralCents))）不计收支。"
            let refund = "原账单含 \(statement.refunds) 笔退款收入，原支出保留。"
            stack.addArrangedSubview(UILabel(neutral + refund, size: 14, color: .secondaryLabel, lines: 0))
        }
        if preview.skipped > 0 {
            stack.addArrangedSubview(UILabel("跳过 \(preview.skipped) 笔重复记录", size: 14, color: .action))
        }
        let message: String
        if preview.entries.isEmpty {
            message = "没有可新增的收支记录。"
        } else if preview.weChat != nil {
            message = "按微信交易单号防重。手动或图片记过的账单可能重复，请核对。"
        } else {
            message = "只新增账单，已有记录不会被覆盖。"
        }
        stack.addArrangedSubview(UILabel(message, size: 14, color: .secondaryLabel, lines: 0))
        let header = UIView()
        header.addSubview(stack)
        stack.snp.makeConstraints { $0.edges.equalToSuperview().inset(UIEdgeInsets(top: 18, left: 22, bottom: 12, right: 22)) }
        tableView.tableHeaderView = header
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let header = tableView.tableHeaderView else { return }
        let target = CGSize(width: tableView.bounds.width, height: UIView.layoutFittingCompressedSize.height)
        let size = header.systemLayoutSizeFitting(target, withHorizontalFittingPriority: .required,
                                                  verticalFittingPriority: .fittingSizeLevel)
        guard header.frame.size != size else { return }
        header.frame.size = size
        tableView.tableHeaderView = header
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        preview.entries.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "entry", for: path) as! LedgerCell
        cell.update(preview.entries[path.row], first: path.row == 0, last: path.row == preview.entries.count - 1, showDate: true)
        return cell
    }

    @objc private func cancel() { dismiss(animated: true) }

    @objc private func save() {
        guard !preview.entries.isEmpty else { return }
        navigationController?.view.isUserInteractionEnabled = false
        Task {
            defer { navigationController?.view.isUserInteractionEnabled = true }
            do {
                let saved = try await preview.save(to: store)
                dismiss(animated: true) { self.completed(saved) }
            } catch { showError(error) }
        }
    }
}
