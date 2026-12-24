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
            ("photo.on.rectangle.angled", "从相册选图", "点「从相册记账」，可同时选择多张支付、收款或账单明细截图，按选图顺序核对。请尽量让金额、交易时间和商家清晰可见。"),
            ("square.and.arrow.up", "从其他 App 分享", "打开图片，点系统分享按钮，选择「\(Bundle.ledgerDisplayName)」。如果找不到，请在分享栏右侧的「更多」中查看。"),
            ("checkmark.circle", "核对多笔账单", "长截图可直接选择，无需裁切。明细截图请保留每笔的商家、带正负号的金额和下方的日期时间。核对推算的年份，点明细可修改，勾选后一起保存。"),
            ("magnifyingglass", "跨月搜索账单", "点账单明细右侧的放大镜，输入商家、备注、分类或金额。用空格组合条件，如「咖啡 15」，还可按月份和收支筛选。"),
            ("tag", "整理「其他」账单", "搜索时将分类选为「其他」。有建议时，点「核对分类建议」，取消勾选不合适的账单后再应用。"),
            ("chart.pie", "查看月支出", "点首页的月支出金额，查看分类占比和商家排行。点分类或商家，可按日期查看每笔支出。"),
            ("calendar", "查看每日收支", "首页按天汇总支出和收入。清晰的单笔支付凭证会自动入账，美团和转账凭证缺少日期时请对照原图核对。轻点账单可修改或删除。"),
            ("doc.text", "导入和导出 CSV", "点首页左上角「简记账」。导出包含全部月份，导入前可核对收支和重复记录。CSV 文件未加密，请妥善保管。"),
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
