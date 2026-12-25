import CryptoKit
import Foundation

struct WeChatSummary {
    var neutralCount = 0
    var neutralCents: Int64 = 0
    var refunds = 0
}

enum WeChatStatement {
    static func decode(_ url: URL) throws -> (entries: [LedgerEntry], summary: WeChatSummary) {
        var summary = WeChatSummary()
        var entries: [LedgerEntry] = []
        var columns: [String: String] = [:]
        var declaredCount: Int?
        var declared: [String: (count: Int, cents: Int64)] = [:]
        let required = ["交易时间", "交易类型", "交易对方", "收/支", "金额(元)", "交易单号"]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 8 * 3600)
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"

        func transactionDate(_ text: String) -> Date? {
            // Excel's serial dates represent local wall time. WeChat uses UTC+8 year round.
            if let days = Double(text), (36526..<73051).contains(days) {
                let seconds = ((days - 25569) * 86400).rounded() - 8 * 3600
                return Date(timeIntervalSince1970: seconds)
            }
            let value = text.replacingOccurrences(of: "/", with: "-")
            guard let date = formatter.date(from: value), formatter.string(from: date) == value else { return nil }
            return date
        }

        try SpreadsheetReader.read(url) { line, row in
            try Task.checkCancellation()
            if columns.isEmpty {
                if row.count == 1, let value = row.values.first?.text, value.hasPrefix("共"), value.hasSuffix("笔记录") {
                    declaredCount = Int(value.dropFirst().dropLast(3))
                }
                if row.count == 1, let value = row.values.first?.text {
                    let parts = value.components(separatedBy: CharacterSet(charactersIn: "：:笔元 ")).filter { !$0.isEmpty }
                    if parts.count == 3, ["收入", "支出", "中性交易"].contains(parts[0]),
                       let count = Int(parts[1]), let cents = Money.cents(parts[2]) {
                        declared[parts[0]] = (count, cents)
                    }
                }
                guard row.values.contains(where: { $0.text == "交易时间" }) else { return }
                for (column, cell) in row {
                    let key = cell.text.folding(options: .widthInsensitive, locale: formatter.locale)
                    guard columns[key] == nil else { throw CSVFailure("第 \(line) 行的表头重复。") }
                    columns[key] = column
                }
                guard required.allSatisfy({ columns[$0] != nil }) else {
                    throw CSVFailure("缺少微信交易明细列，请选择微信支付导出的原始 Excel 账单。")
                }
                return
            }
            func field(_ key: String) -> String { columns[key].flatMap { row[$0]?.text } ?? "" }
            func invalid(_ message: String) -> CSVFailure { CSVFailure("微信账单第 \(line) 行\(message)。") }
            guard let cents = Money.inputCents(field("金额(元)")) else { throw invalid("金额无效") }
            let kind = field("收/支")
            if ["/", "中性交易", "不计收支"].contains(kind) {
                summary.neutralCount += 1
                summary.neutralCents += cents
                return
            }
            guard let direction = Direction(rawValue: kind) else { throw invalid("收支方向无法识别") }
            guard let date = transactionDate(field("交易时间")) else { throw invalid("交易时间无效") }
            guard let idColumn = columns["交易单号"], let id = row[idColumn], !id.numeric, id.text != "/" else {
                throw invalid("交易单号缺失或已被转为数字，请使用原始文件")
            }

            let type = field("交易类型")
            let status = field("当前状态")
            let merchant = field("交易对方") == "/" ? "" : field("交易对方")
            let product = field("商品")
            let memo = field("备注")
            // A refunded expense and the refund credit are separate rows in the statement.
            let refund = direction == .income && (type.contains("退款") || status.contains("退款"))
            let category: Category
            if refund {
                category = .refund
                summary.refunds += 1
            } else if type.contains("红包") {
                category = .redPacket
            } else if type == "转账" || type == "群收款" {
                category = .transfer
            } else {
                category = Category.infer(from: merchant, details: [product, memo, type], direction: direction)
            }
            var parts: [String] = []
            for value in [product, memo, type, status.contains("退") ? status : ""] {
                if !["", "/", merchant, "商户消费"].contains(value), !parts.contains(value) { parts.append(value) }
            }
            let digest = SHA256.hash(data: Data(id.text.utf8))
            let key = "wechat:" + digest.map { String(format: "%02x", $0) }.joined()
            entries.append(LedgerEntry(direction: direction, cents: cents, merchant: merchant, category: category,
                                       date: date, note: parts.joined(separator: " · "), fingerprint: key))
        }
        guard !columns.isEmpty else { throw CSVFailure("未找到微信支付账单表头，请选择微信导出的 .xlsx 文件。") }
        let count = entries.count + summary.neutralCount
        if let declaredCount, count != declaredCount {
            throw CSVFailure("微信账单标有 \(declaredCount) 笔，实际读取 \(count) 笔，请检查文件是否完整。")
        }
        guard count > 0 else { throw CSVFailure("这份微信账单中没有交易明细。") }
        // Reconcile the original rows before dropping duplicates from this or a previous import.
        let totals = LedgerTotals(entries)
        let incomeCount = entries.filter { $0.direction == .income }.count
        let actual = ["收入": (incomeCount, totals.income), "支出": (entries.count - incomeCount, totals.expense),
                      "中性交易": (summary.neutralCount, summary.neutralCents)]
        for (kind, expected) in declared {
            if let value = actual[kind], value != expected {
                throw CSVFailure("微信账单的「\(kind)」明细与表头汇总不符，请重新导出后再试。")
            }
        }
        return (entries, summary)
    }
}
