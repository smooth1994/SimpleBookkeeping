import Foundation

struct ReceiptLine {
    var text: String
    var confidence: Float = 1
}

struct ReceiptDraft {
    var entry: LedgerEntry
    var reviewReason: String?
    var canSaveAutomatically: Bool { reviewReason == nil }
}

/// Conservative rules for a single CNY transaction, not a bank statement or an order list.
struct ReceiptParser {
    private struct Candidate {
        let cents: Int64
        let priority: Int
        let confidence: Float
        let sign: String
        let marked: Bool
    }

    private static let price = try! NSRegularExpression(pattern:
        #"(?<![\d.,:/-])([+\-]?)[¥]?([+\-]?)((?:\d{1,3}(?:,\d{3}){1,2}|\d{1,9})(?:\.\d{1,2})?)(元?)(?![\d.,:/年月日%折-])"#)
    private static let date = try! NSRegularExpression(pattern:
        #"(?<!\d)(20\d{2})[年./-](\d{1,2})[月./-](\d{1,2})日?(?:[T ]?(\d{1,2}):(\d{2})(?::(\d{2}))?)?(?!\d)"#)
    private static let merchant = try! NSRegularExpression(pattern:
        #"^(?:商户全称|商户名称|商家名称|收款方|付款方|交易对方|对方户名|商家|商户|付款给|支付给|扫二维码付款给|向)(?:[:：]?)(.*)$"#)
    private static let paidLabels = ["实付金额", "实际支付", "实付款", "实付", "支付金额", "付款金额", "实收", "到账金额", "收款金额", "退款金额", "交易金额", "转账金额", "本次支付", "实扣"]
    private static let totals = ["合计", "总计", "总金额", "订单金额", "应付", "金额"]
    private static let incomeWords = ["收到退款", "退款成功", "退款到账", "收款成功", "收钱成功", "到账金额", "收款金额", "已收款", "收入", "转账收款", "转入成功", "工资到账"]
    private static let expenseWords = ["支付成功", "付款成功", "交易成功", "已支付", "已付款", "已完成", "扫码付款", "转账成功", "支出", "消费成功", "扣款成功", "实付", "实际支付", "实扣"]

    static func parse(_ observations: [ReceiptLine], now: Date = Date()) -> ReceiptDraft {
        let lines = observations.compactMap { input -> ReceiptLine? in
            let text = input.text.folding(options: .widthInsensitive, locale: Locale(identifier: "zh_CN"))
                .replacingOccurrences(of: "￥", with: "¥").replacingOccurrences(of: "−", with: "-")
                .replacingOccurrences(of: "–", with: "-").filter { !$0.isWhitespace }
            return text.isEmpty ? nil : ReceiptLine(text: text, confidence: input.confidence)
        }
        let texts = lines.map(\.text)
        let fullText = texts.joined(separator: "\n")
        let candidates = amounts(lines)
        let highest = candidates.map(\.priority).max() ?? 0
        let best = candidates.filter { $0.priority == highest }
        let amount = best.first
        let income = fullText.hasAny(incomeWords) || amount?.sign == "+"
        let expense = fullText.hasAny(expenseWords) || amount?.sign == "-"
        let merchant = merchantName(texts)
        let context = ["账单详情", "交易时间", "付款时间", "商户名称", "收款方", "交易对方"]
        let hasReceiptContext = fullText.hasAny(expenseWords + incomeWords + paidLabels + context) || !merchant.isEmpty
        // Vision can assign 0.5 to a perfectly legible mixed Chinese/number line.
        // Require independent payment evidence as well as a currency mark at this confidence.
        let supported = amount?.marked == true && fullText.hasAny(["支付成功", "付款成功", "收款成功", "退款成功", "交易成功", "已支付", "已付款"])
        let threshold: Float = supported ? 0.5 : 0.75
        let date = transactionDate(texts)
        var entry = LedgerEntry()
        entry.cents = amount?.cents ?? 0
        entry.date = date ?? now
        entry.direction = income ? .income : .expense
        entry.merchant = merchant
        entry.category = Category.infer(from: merchant + "\n" + fullText)

        let reason: String?
        if fullText.isEmpty {
            reason = "没有识别到文字，请对照图片填写。"
        } else if fullText.uppercased().hasAny(["$", "€", "£", "USD", "HKD", "JPY", "港币", "美元", "日元", "欧元"]) {
            entry.cents = 0
            reason = "图片中可能有外币。账本使用人民币，请换算后填写。"
        } else if fullText.hasAny(["支付失败", "付款失败", "交易失败", "已关闭", "交易关闭", "已取消", "待付款", "待支付", "等待付款", "未支付", "退款中", "处理中", "待收款", "已退回", "已撤销", "支付中"]) {
            reason = "交易可能未完成，请先确认是否需要记账。"
        } else if fullText.hasAny(paidLabels) && highest < 4 {
            entry.cents = 0
            reason = "实付或到账金额不清晰，请勿将订单原价记为实付。"
        } else if amount == nil {
            reason = "没有找到明确的交易金额，请对照图片填写。"
        } else if best.count > 1 || fullText.hasAny(["账单列表", "交易明细列表", "月账单"]) {
            reason = "检测到多笔金额，请确认要记的这一笔。"
        } else if !hasReceiptContext || highest < 2 || (amount?.confidence ?? 0) < threshold {
            reason = "金额识别不够确定，请核对后保存。"
        } else if income == expense || (fullText.contains("退款") && !income) {
            reason = "请确认这笔是收入还是支出。"
        } else if (date == nil && texts.contains(where: { $0.hasAny(["时间", "日期"]) || $0.matches(Self.date) })) || (date ?? now) > now.addingTimeInterval(300) {
            reason = "交易时间不确定，请核对日期。"
        } else {
            reason = nil
        }
        return ReceiptDraft(entry: entry, reviewReason: reason)
    }

    private static func amounts(_ lines: [ReceiptLine]) -> [Candidate] {
        var result: [Candidate] = []
        var priorLabel = 0
        for line in lines {
            let text = line.text
            let previous = priorLabel
            priorLabel = 0
            if text.hasAny(["订单号", "流水号", "交易单号", "商户单号", "单据号", "卡号", "手机号", "尾号"]) { continue }
            let strong = text.hasAny(paidLabels)
            let total = text.hasAny(totals)
            if !strong && text.hasAny(["优惠", "减免", "折扣", "余额", "积分", "立减", "红包抵扣", "原价", "找零", "手续费", "服务费", "运费", "小计", "已省"]) { continue }
            let rank = strong ? 4 : (total ? 2 : previous)
            // A label colon is not part of a clock time, e.g. “实付金额：28.50”.
            let valueText = text.replacingOccurrences(of: #"(?<=[\p{Han}]):"#, with: "", options: .regularExpression)
            let matches = price.matches(in: valueText, range: NSRange(valueText.startIndex..., in: valueText))
            if matches.isEmpty && (strong || total) { priorLabel = rank }
            for match in matches {
                let raw = valueText.substring(match, 0)
                let number = valueText.substring(match, 3)
                let sign = valueText.substring(match, 1) + valueText.substring(match, 2)
                let marked = raw.contains("¥") || raw.contains("元") || !sign.isEmpty
                let standalone = text == raw || text.hasAny(expenseWords + incomeWords)
                guard rank > 0 || marked || (standalone && number.contains(".")),
                      let cents = Money.cents(number) else { continue }
                let priority = rank > 0 ? rank : (marked ? 2 : 1)
                result.append(Candidate(cents: cents, priority: priority, confidence: line.confidence,
                                        sign: sign, marked: marked))
            }
        }
        return result
    }

    private static func transactionDate(_ texts: [String]) -> Date? {
        let preferred = texts.filter { $0.hasAny(["付款时间", "支付时间", "交易时间", "收款时间", "到账时间"]) }
        let calendar = Calendar.ledger
        for text in preferred + texts {
            guard let match = date.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { continue }
            let parts = (1...6).map { Int(text.substring(match, $0)) ?? 0 }
            let components = DateComponents(year: parts[0], month: parts[1], day: parts[2],
                                            hour: parts[3], minute: parts[4], second: parts[5])
            if let value = calendar.date(from: components), calendar.date(value, matchesComponents: components) { return value }
        }
        return nil
    }

    private static func merchantName(_ texts: [String]) -> String {
        for (index, text) in texts.enumerated() {
            guard let match = merchant.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { continue }
            var name = text.substring(match, 1)
            if name.isEmpty, index + 1 < texts.count { name = texts[index + 1] }
            if text.hasPrefix("向") && name.hasSuffix("付款") { name.removeLast(2) }
            if validName(name) { return name }
        }
        // WeChat/Alipay often put a store name directly above a large signed amount.
        return texts.prefix(10).first { text in
            validName(text) && text.hasAny(["店", "超市", "便利", "商行", "咖啡", "餐厅", "面馆", "地铁", "出行", "公司", "食堂", "茶饮", "饭馆", "药房", "麦当劳", "肯德基", "星巴克"])
        } ?? ""
    }

    private static func validName(_ name: String) -> Bool {
        (2...40).contains(name.count) && name.contains(where: \.isLetter) &&
        !name.hasAny(["¥", "金额", "时间", "方式", "单号", "订单", "服务", "状态", "成功", "商户号", "详情", "支付凭证", ":"])
    }
}

private extension String {
    func hasAny(_ options: [String]) -> Bool { options.contains(where: contains) }
    func matches(_ pattern: NSRegularExpression) -> Bool {
        pattern.firstMatch(in: self, range: NSRange(startIndex..., in: self)) != nil
    }
    func substring(_ match: NSTextCheckingResult, _ index: Int) -> String {
        guard let range = Range(match.range(at: index), in: self) else { return "" }
        return String(self[range])
    }
}
