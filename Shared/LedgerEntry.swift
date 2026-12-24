import Foundation

enum Direction: String, CaseIterable, Codable {
    case expense = "支出"
    case income = "收入"
}

enum Category: String, CaseIterable, Codable {
    case dining = "餐饮", shopping = "购物", transit = "交通", daily = "生活"
    case leisure = "娱乐", health = "医疗", salary = "工资", refund = "退款", other = "其他"

    var symbol: String {
        switch self {
        case .dining: return "fork.knife"
        case .shopping: return "bag.fill"
        case .transit: return "tram.fill"
        case .daily: return "house.fill"
        case .leisure: return "gamecontroller.fill"
        case .health: return "cross.case.fill"
        case .salary: return "briefcase.fill"
        case .refund: return "arrow.uturn.backward.circle.fill"
        case .other: return "tag.fill"
        }
    }

    static func infer(from text: String) -> Category {
        let keywords: [(Category, [String])] = [
            (.refund, ["退款成功", "退款到账", "收到退款"]),
            (.salary, ["工资", "薪资", "薪酬"]),
            (.dining, ["餐", "饭", "茶饮", "奶茶", "咖啡", "面馆", "外卖", "食堂", "烘焙", "汉堡", "火锅", "小吃", "烧腊", "瑞幸", "星巴克", "麦当劳", "肯德基"]),
            (.transit, ["地铁", "轨道交通", "打车", "出行", "滴滴", "公交", "加油", "停车", "铁路", "单车", "高铁"]),
            (.health, ["医", "药房", "药店", "诊所"]),
            (.daily, ["物业", "电费", "水费", "燃气", "话费", "宽带", "房租"]),
            (.leisure, ["电影", "游戏", "会员", "音乐", "娱乐"]),
            (.shopping, ["超市", "百货", "便利店", "商场", "京东", "淘宝", "天猫", "拼多多", "商城"])
        ]
        return keywords.first { $0.1.contains(where: text.contains) }?.0 ?? .other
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

    var title: String { merchant.isEmpty ? category.rawValue : merchant }
    var signedAmount: String { (direction == .expense ? "−" : "+") + "¥" + Money.string(cents) }
}

struct LedgerTotals {
    private(set) var expense: Int64 = 0
    private(set) var income: Int64 = 0

    init(_ entries: [LedgerEntry]) {
        for entry in entries {
            switch entry.direction {
            case .expense: expense += entry.cents
            case .income: income += entry.cents
            }
        }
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
