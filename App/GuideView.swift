import SnapKit
import UIKit

final class GuideView: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .canvas
        title = "如何用图片记账"
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "完成", style: .done, target: self, action: #selector(close))
        let scroll = UIScrollView()
        view.addSubview(scroll)
        scroll.snp.makeConstraints { $0.edges.equalTo(view.safeAreaLayoutGuide) }
        let art = EmptyReceipt()
        art.backgroundColor = .clear
        art.snp.makeConstraints { $0.height.equalTo(116) }
        let stack = UIStackView([art], spacing: 26)
        scroll.addSubview(stack)
        stack.snp.makeConstraints {
            $0.edges.equalTo(scroll.contentLayoutGuide).inset(24)
            $0.width.equalTo(scroll.frameLayoutGuide).offset(-48)
        }
        let tips = [
            ("photo.on.rectangle.angled", "从相册选图", "点「从相册记账」，选择一张支付成功或收款截图。请尽量让金额、交易时间和商家清晰可见。"),
            ("square.and.arrow.up", "从其他 App 分享", "打开图片，点系统分享按钮，选择「SimpleBookkeeping」。如果找不到，请在分享栏右侧的「更多」中查看。"),
            ("checkmark.circle", "自动保存，随时修改", "一次识别一张图片、一笔人民币交易。信息不明确时会请你核对。没有显示日期时默认使用当前时间。轻点已保存的账单即可修改或删除。"),
            ("lock", "你的账本留在本机", "图片在本机识别，不保留原图和完整识别文本。卸载应用可能丢失账单。")
        ]
        for (symbol, heading, text) in tips {
            let icon = UIImageView(image: UIImage(systemName: symbol))
            icon.contentMode = .scaleAspectFit
            icon.snp.makeConstraints { $0.size.equalTo(23) }
            let body = UIStackView([UILabel(heading, size: 17, weight: .semibold),
                                    UILabel(text, size: 15, color: .secondaryLabel, lines: 0)], spacing: 8)
            let row = UIStackView([icon, body], axis: .horizontal, spacing: 14)
            row.alignment = .top
            stack.addArrangedSubview(row)
        }
    }
    @objc private func close() { dismiss(animated: true) }
}

final class MonthChooser: UIViewController, UIPickerViewDataSource, UIPickerViewDelegate {
    private let selected: Date
    private let complete: (Date) -> Void
    private let picker = UIPickerView()
    private let years: ClosedRange<Int>

    init(selected: Date, complete: @escaping (Date) -> Void) {
        self.selected = selected
        self.complete = complete
        let year = Calendar.ledger.component(.year, from: selected)
        years = min(1970, year)...max(2100, year)
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("Use init(selected:complete:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .canvas
        title = "选择月份"
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "取消", style: .plain, target: self, action: #selector(close))
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "确定", style: .done, target: self, action: #selector(confirm))
        picker.delegate = self
        picker.dataSource = self
        picker.selectRow(Calendar.ledger.component(.year, from: selected) - years.lowerBound, inComponent: 0, animated: false)
        picker.selectRow(Calendar.ledger.component(.month, from: selected) - 1, inComponent: 1, animated: false)
        let today = UIButton.ledger("回到本月") { [weak self] in self?.complete(Date()); self?.close() }
        let stack = UIStackView([picker, today], spacing: 10)
        view.addSubview(stack)
        stack.snp.makeConstraints {
            $0.horizontalEdges.equalToSuperview().inset(24)
            $0.top.equalTo(view.safeAreaLayoutGuide)
            $0.bottom.lessThanOrEqualTo(view.safeAreaLayoutGuide).offset(-10)
        }
    }

    func numberOfComponents(in pickerView: UIPickerView) -> Int { 2 }
    func pickerView(_ pickerView: UIPickerView, numberOfRowsInComponent component: Int) -> Int { component == 0 ? years.count : 12 }
    func pickerView(_ pickerView: UIPickerView, titleForRow row: Int, forComponent component: Int) -> String? {
        component == 0 ? "\(row + years.lowerBound) 年" : "\(row + 1) 月"
    }
    @objc private func close() { dismiss(animated: true) }
    @objc private func confirm() {
        let year = picker.selectedRow(inComponent: 0) + years.lowerBound
        let month = picker.selectedRow(inComponent: 1) + 1
        if let date = Calendar.ledger.date(from: DateComponents(year: year, month: month, day: 1)) { complete(date) }
        close()
    }
}
