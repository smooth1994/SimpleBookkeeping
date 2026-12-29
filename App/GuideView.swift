import SnapKit
import UIKit

final class GuideView: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .canvas
        title = "记账指南"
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
            ("photo.on.rectangle.angled", "从相册选图", "点「从相册记账」，可同时选择多张支付、收款或账单明细截图，按选图顺序核对。清晰的单张支付凭证可自动入账。请核对金额、交易时间和商家。"),
            ("briefcase", "从截图记工资", "点「从相册记账」，选择包含金额和所属年月的「薪资查询」截图。工资按次月 10 日记为收入，所属月份保留在备注里。"),
            ("calendar", "收支日历", "点「账单明细」旁的日历查看每日收支，带加号的是收入。选一天查看明细，点「＋ 记一笔」可按当天日期补账。左右滑动切月，点「今天」返回。"),
            ("trash", "快捷删除", "在首页或日历中左滑账单，点「删除」。核对时间、商家或分类和金额后确认，删除后无法恢复。"),
            ("plus.square.on.square", "再记一笔", "在首页、搜索结果或支出明细中左滑一笔账，点「再记一笔」。新账单使用当前时间，核对后保存。"),
            ("pencil", "连续补账", "点「手动记」，选常用分类或点最右侧的图标查看全部分类。点「保存并继续」会记下这一笔，并保留收支方向和手选时间。"),
            ("doc", "从其他 App 打开图片", "在支持「打开方式」的 App 中，选中图片，用「\(Bundle.ledgerDisplayName)」打开并核对后保存。也可以将图片保存到相册后导入。"),
            ("checkmark.circle", "核对多笔账单", "长截图可直接选择，无需裁切。明细截图请保留每笔的商家、带正负号的金额和下方的日期时间。核对推算的年份，点明细可修改，勾选后一起保存。"),
            ("magnifyingglass", "跨月搜索账单", "点账单明细右侧的放大镜，输入商家、备注、分类或金额。用空格组合条件，如「咖啡 15」，还可按月份和收支筛选。"),
            ("tag", "整理「其他」账单", "搜索时将分类选为「其他」。有建议时，点「核对分类建议」，取消勾选不合适的账单后再应用。"),
            ("target", "设置月度预算", "点首页「月度预算」，填写月总额，按需给分类设限。已设预算的月份可点「编辑」调整。切到下个月，可沿用上月预算并核对后保存。收入不抵扣支出，CSV 只备份账单。"),
            ("chart.pie", "查看月支出", "点首页的月支出金额，查看分类占比和商家排行。点分类或商家，可按日期查看每笔支出。"),
            ("list.bullet", "查看每日收支", "左右滑动首页月支出卡片即可切换月份，点「本月」返回。每天都有收支小计，轻点账单可修改或删除。"),
            ("calendar.badge.clock", "查看年度账单", "点首页左上角「简记账」→「年度账单」，查看全年总支出、总收入和盈余。点年份可切换，点任一支出或收入分类可查看当年的逐笔明细。"),
            ("doc.text", "导入和导出账单", "点左上角「简记账」→「导入数据」，选择微信支付导出的 .xlsx 或 CSV 备份。微信中性交易不计入收支，退款按原流水记入收入。导出的 CSV 包含全部月份，请妥善保管。"),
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

final class PeriodChooser: UIViewController, UIPickerViewDataSource, UIPickerViewDelegate {
    private let period: LedgerPeriod
    private let selected: Date
    private let complete: (Date) -> Void
    private let picker = UIPickerView()
    private let years: ClosedRange<Int>

    init(selected: Date, period: LedgerPeriod = .month, complete: @escaping (Date) -> Void) {
        self.period = period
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
        title = period == .year ? "选择年份" : "选择月份"
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "取消", style: .plain, target: self, action: #selector(close))
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "确定", style: .done, target: self, action: #selector(confirm))
        picker.delegate = self
        picker.dataSource = self
        picker.selectRow(Calendar.ledger.component(.year, from: selected) - years.lowerBound, inComponent: 0, animated: false)
        if period == .month {
            picker.selectRow(Calendar.ledger.component(.month, from: selected) - 1, inComponent: 1, animated: false)
        }
        let today = UIButton.ledger(period == .year ? "回到今年" : "回到本月") { [weak self] in self?.complete(Date()); self?.close() }
        let stack = UIStackView([picker, today], spacing: 10)
        view.addSubview(stack)
        stack.snp.makeConstraints {
            $0.horizontalEdges.equalToSuperview().inset(24)
            $0.top.equalTo(view.safeAreaLayoutGuide)
            $0.bottom.lessThanOrEqualTo(view.safeAreaLayoutGuide).offset(-10)
        }
    }

    func numberOfComponents(in pickerView: UIPickerView) -> Int { period == .year ? 1 : 2 }
    func pickerView(_ pickerView: UIPickerView, numberOfRowsInComponent component: Int) -> Int { component == 0 ? years.count : 12 }
    func pickerView(_ pickerView: UIPickerView, titleForRow row: Int, forComponent component: Int) -> String? {
        component == 0 ? "\(row + years.lowerBound) 年" : "\(row + 1) 月"
    }
    @objc private func close() { dismiss(animated: true) }
    @objc private func confirm() {
        let year = picker.selectedRow(inComponent: 0) + years.lowerBound
        let month = period == .year ? 1 : picker.selectedRow(inComponent: 1) + 1
        if let date = Calendar.ledger.date(from: DateComponents(year: year, month: month, day: 1)) { complete(date) }
        close()
    }
}
