import Foundation

enum Direction: String, CaseIterable, Codable {
    case expense = "支出"
    case income = "收入"
}

enum Category: String, CaseIterable, Codable {
    case dining = "餐饮", shopping = "购物", transit = "交通", daily = "生活"
    case leisure = "娱乐", health = "医疗", education = "教育", lodging = "住宿"
    case transfer = "转账", redPacket = "红包", salary = "工资", refund = "退款", other = "其他"

    /// Most frequent first, breaking ties by the most recent use.
    static func shortcuts(for direction: Direction, recent: [Category]) -> [Category] {
        let defaults: [Category] = direction == .expense
            ? [.dining, .transit, .shopping, .daily] : [.salary, .transfer, .redPacket, .refund]
        let uses = Dictionary(grouping: recent.indices.filter { recent[$0] != .other }) { recent[$0] }
        let ranked = uses.sorted { a, b in
            a.value.count == b.value.count ? a.value[0] < b.value[0] : a.value.count > b.value.count
        }.map(\.key)
        return Array((ranked + defaults.filter { !ranked.contains($0) }).prefix(4))
    }

    var symbol: String {
        switch self {
        case .dining: return "fork.knife"
        case .shopping: return "bag.fill"
        case .transit: return "tram.fill"
        case .daily: return "house.fill"
        case .leisure: return "gamecontroller.fill"
        case .health: return "cross.case.fill"
        case .education: return "book.fill"
        case .lodging: return "bed.double.fill"
        case .transfer: return "arrow.left.arrow.right"
        case .redPacket: return "gift.fill"
        case .salary: return "briefcase.fill"
        case .refund: return "arrow.uturn.backward.circle.fill"
        case .other: return "tag.fill"
        }
    }

    // Specific services outrank broad platforms. For example, 美团买药 and 美团单车
    // should not inherit the default category of a generic 美团 order.
    private static let services: [(Category, [String])] = [
        (.health, [
            "医院", "医疗", "医药", "门诊", "挂号", "药房", "药店", "大药", "药业",
            "药品", "买药", "诊所", "口腔", "体检", "社康", "健康中心", "京东健康", "美团健康",
            "医保缴费", "海王星辰", "老百姓大药房"
        ]),
        (.transit, [
            "地铁", "轨道交通", "轨道运输", "公交", "巴士", "深圳通", "羊城通", "乘车", "打车",
            "出租车", "网约车", "顺风车", "出行", "滴滴", "嘀嗒", "曹操专车", "高德叫车", "单车",
            "哈啰", "青桔", "骑行", "车费", "车票", "公共交通", "交通出行", "交通运输", "客运",
            "深圳巴士", "铁路", "高铁", "中铁网络", "中国铁道", "铁路12306", "机票", "航空公司", "南方航空",
            "东方航空", "航空客运", "机场快线", "停车", "车场", "通行费", "高速公路", "加油", "中石化",
            "中石油", "中国石化", "中国石油", "充电桩", "汽车充电", "洗车", "汽修", "代驾"
        ]),
        (.lodging, [
            "酒店", "宾馆", "旅馆", "民宿", "住宿", "客栈", "青旅", "全季", "如家",
            "汉庭", "亚朵", "锦江之星", "订房"
        ]),
        (.education, [
            "学费", "教育", "培训", "课程", "补习", "幼儿园", "书店", "图书", "考试费",
            "报名费", "学而思", "驾校"
        ]),
        (.daily, [
            "生活缴费", "物业", "电费", "水费", "水务", "供电", "电网", "燃气", "天然气",
            "话费", "流量包", "宽带", "中国移动", "中国联通", "中国电信", "通信费", "通讯费", "房租",
            "租金", "家政", "维修", "理发", "美发", "洗衣", "快递", "快运", "物流",
            "顺丰", "菜鸟裹裹", "丰巢", "充电宝", "共享充电", "怪兽充电", "街电", "小电科技"
        ]),
        (.leisure, [
            "娱乐", "电影", "影城", "影院", "演出", "门票", "景区", "乐园", "游戏",
            "音乐", "视频会员", "影视会员", "会员订阅", "会员续费", "腾讯视频", "优酷", "爱奇艺", "哔哩哔哩",
            "芒果tv", "bilibili", "网易云", "猫眼", "淘票票", "大麦网", "ktv", "健身", "游泳",
            "羽毛球", "台球", "网吧"
        ]),
        (.shopping, [
            "买菜", "生鲜", "鲜生", "果蔬", "蔬菜", "水果", "菜市场", "农贸", "菜店",
            "百果园", "朴朴", "盒马", "小象超市", "叮咚买菜", "美团优选", "多多买菜", "超市", "百货",
            "便利店", "便利商店", "便利超市", "商场", "商城", "商贸", "零售", "小卖部", "沃尔玛",
            "山姆会员", "山姆超市", "华润万家", "永辉", "天虹", "大润发", "钱大妈", "美宜佳", "全家便利",
            "罗森", "7-eleven", "711便利", "屈臣氏", "名创优品", "优衣库", "服饰", "服装", "文具",
            "数码", "电器", "五金", "家居", "美妆", "母婴", "日用品"
        ]),
        (.dining, [
            "餐饮", "餐厅", "餐馆", "餐吧", "快餐", "早餐", "午餐", "晚餐", "西餐",
            "中餐", "点餐", "饭", "用餐", "简餐", "正餐", "套餐饭", "餐食", "茶餐",
            "酒楼", "美食", "外卖", "食堂", "食府", "小吃", "夜宵", "宵夜", "大排档",
            "私房菜", "湘菜", "川菜", "烧腊", "烧烤", "烤肉", "烤鱼", "烤鸭", "烧鹅",
            "烧味", "火锅", "麻辣烫", "冒菜", "串串", "炸鸡", "鸡排", "卤味", "熟食",
            "汉堡", "披萨", "寿司", "日料", "牛排", "面馆", "面店", "面食", "拉面",
            "拌面", "小面", "米粉", "粉店", "粉馆", "螺蛳粉", "肠粉", "汤粉", "粉面",
            "饺子", "水饺", "包子", "馄饨", "粥铺", "粥店", "煎饼", "沙县", "兰州牛肉",
            "黄焖鸡", "茶饮", "奶茶", "茶楼", "茶馆", "咖啡", "面包", "烘焙", "甜品",
            "蛋糕", "糖水", "零食", "瑞幸", "库迪", "星巴克", "luckin", "starbucks", "coffee",
            "麦当劳", "肯德基", "kfc", "必胜客", "海底捞", "真功夫", "老乡鸡", "华莱士", "塔斯汀",
            "喜茶", "奈雪", "蜜雪冰城", "茶百道", "霸王茶姬", "古茗", "沪上阿姨", "一点点", "益禾堂",
            "茉莉奶白", "茶颜悦色"
        ])
    ]

    private static let platforms: [(Category, [String])] = [
        (.shopping, [
            "京东", "淘宝", "天猫", "拼多多", "唯品会", "得物", "闲鱼", "抖音电商", "快手小店",
            "小红书商城", "苏宁易购", "1688商城", "美团闪购"
        ]),
        (.dining, [
            "美团", "饿了么", "大众点评", "三快在线", "三快科技"
        ])
    ]

    static func infer(from merchant: String, details: [String] = [], direction: Direction? = nil) -> Category {
        func normalize(_ text: String) -> String {
            text.folding(options: [.widthInsensitive, .caseInsensitive], locale: Locale(identifier: "zh_CN"))
                .filter { !$0.isWhitespace }
        }
        let name = normalize(merchant)
        // Payment channels, references and discounts can mention unrelated brands.
        let ignored = ["支付方式", "付款方式", "收款方式", "订单号", "交易单号", "商户单号", "银行卡",
                       "支付渠道", "付款渠道", "优惠", "立减", "抵扣", "积分", "商户号", "交易流水", "转账单号"]
        let descriptions = details.map(normalize).filter { line in
            !line.isEmpty && !ignored.contains(where: line.hasPrefix)
        }
        let lines = [name] + descriptions
        let text = lines.joined(separator: "\n")
        func contains(_ terms: [String]) -> Bool { terms.contains(where: text.contains) }

        if direction != .expense {
            if contains(["退款成功", "退款到账", "收到退款", "已退款", "退货退款", "原路退回", "退费", "退款-"]) ||
                (direction == .income && name.contains("退款")) { return .refund }
            if contains(["工资", "薪资", "薪酬", "发薪", "代发工资", "年终奖", "绩效奖金"]) { return .salary }
        }
        if lines.contains(where: { line in
            line.contains("红包") && !["抵扣", "优惠", "立减", "可用", "领取优惠"].contains(where: line.contains)
        }) { return .redPacket }

        func match(_ source: String, _ rules: [(Category, [String])]) -> Category? {
            rules.first { $0.1.contains(where: source.contains) }?.0
        }
        if name == "12306" { return .transit }
        if name == "1688" { return .shopping }
        if let service = match(name, services) { return service }
        if let service = match(descriptions.joined(separator: "\n"), services) { return service }
        if contains(["转账", "转帐", "转给", "汇款", "向你转入", "银行转入", "银行转出"]) { return .transfer }
        if let platform = match(text, platforms) { return platform }
        if name == "会员" || contains(["会员费", "开通会员", "会员月卡"]) { return .leisure }
        return .other
    }
}

struct LedgerEntry: Identifiable, Codable, Equatable {
    var id = UUID()
    var direction: Direction = .expense
    var cents: Int64 = 0
    var merchant = ""
    var category: Category = .other
    var date = Date()
    var note = ""
    var fingerprint: String?
    var createdAt = Date()

    /// A repeat is a fresh manual draft. Never inherit the source receipt's identity.
    func repeated(at now: Date = Date()) -> LedgerEntry {
        LedgerEntry(direction: direction, cents: cents, merchant: merchant, category: category,
                    date: now, note: note, createdAt: now)
    }

    var suggestedCategory: Category {
        Category.infer(from: merchant, details: [note], direction: direction)
    }

    var title: String { merchant.isEmpty ? category.rawValue : merchant }
    var signedAmount: String { (direction == .expense ? "−" : "+") + "¥" + Money.string(cents) }
}

struct LedgerTotals {
    private(set) var expense: Int64 = 0
    private(set) var income: Int64 = 0
    var balance: Int64 { income - expense }

    init(expense: Int64, income: Int64) {
        self.expense = expense
        self.income = income
    }

    init(_ entries: [LedgerEntry]) {
        for entry in entries {
            switch entry.direction {
            case .expense: expense += entry.cents
            case .income: income += entry.cents
            }
        }
    }
}

struct AnnualReport {
    struct Group {
        let category: Category
        let cents: Int64
        let count: Int
    }

    struct Section {
        let direction: Direction
        let groups: [Group]
        var total: Int64 { groups.reduce(0) { $0 + $1.cents } }
        var count: Int { groups.reduce(0) { $0 + $1.count } }
    }

    let sections: [Section]
    let totals: LedgerTotals

    init(groups: [Direction: [Group]]) {
        sections = Direction.allCases.compactMap { direction in
            guard let rows = groups[direction], !rows.isEmpty else { return nil }
            return Section(direction: direction, groups: rows)
        }
        totals = LedgerTotals(expense: sections.first { $0.direction == .expense }?.total ?? 0,
                              income: sections.first { $0.direction == .income }?.total ?? 0)
    }
}

struct LedgerDay {
    let date: Date
    let entries: [LedgerEntry]
    var totals: LedgerTotals { LedgerTotals(entries) }

    static func group(_ entries: [LedgerEntry]) -> [LedgerDay] {
        let calendar = Calendar.ledger
        return Dictionary(grouping: entries) { calendar.startOfDay(for: $0.date) }
            .map { LedgerDay(date: $0.key, entries: $0.value) }
            .sorted { $0.date > $1.date }
    }
}

enum Money {
    /// Allow common keypad shorthand and pasted RMB prices only in the editor.
    static func inputCents(_ input: String) -> Int64? {
        var text = input.folding(options: .widthInsensitive, locale: Locale(identifier: "zh_CN"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if text.first == "¥" { text.removeFirst() }
        if text.last == "元" { text.removeLast() }
        text = text.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix(".") { text = "0" + text }
        if text.hasSuffix(".") { text += "0" }
        return cents(text)
    }

    // Keep amounts in fen, including while parsing and adding up monthly totals.
    static func cents(_ input: String) -> Int64? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.range(of: #"^(?:[0-9]{1,9}|[0-9]{1,3}(?:,[0-9]{3}){1,2})(?:\.[0-9]{1,2})?$"#,
                         options: .regularExpression) != nil else { return nil }
        let parts = text.replacingOccurrences(of: ",", with: "").split(separator: ".")
        guard let yuan = Int64(parts[0]) else { return nil }
        let fraction = parts.count == 2 ? String(parts[1]) : ""
        let amount = yuan * 100 + (Int64((fraction + "00").prefix(2)) ?? 0)
        return amount > 0 ? amount : nil
    }

    static func string(_ cents: Int64, grouped: Bool = true) -> String {
        let units = cents.magnitude / 100
        let whole = grouped ? units.formatted(.number.locale(Locale(identifier: "zh_CN"))) : String(units)
        return (cents < 0 ? "−" : "") + whole + String(format: ".%02d", Int(cents.magnitude % 100))
    }
}

extension Calendar {
    static var ledger: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }
}
