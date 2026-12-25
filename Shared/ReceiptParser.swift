import Foundation

struct ReceiptLine {
    var text: String
    var confidence: Float = 1
    var brokenAmount = false
}

struct ReceiptDraft {
    var entry: LedgerEntry
    var reviewReason: String?
    var canSaveAutomatically: Bool { reviewReason == nil }
}

/// Separate signed statement rows from single receipts with discounts and totals.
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
        #"(?<![\d¥+./-])(?:(20\d{2})[年./-])?(\d{1,2})[月./-](\d{1,2})日?(?:\(?(?:周|星期)[一二三四五六日天]\)?)?(?:T?(上午|下午|晚上|凌晨|中午)?(\d{1,2}):(\d{2})(?::(\d{2}))?)?(?![\d:])"#)
    private static let merchant = try! NSRegularExpression(pattern:
        #"^(?:商户全称|商户名称|商家名称|收款方|付款方|交易对方|对方户名|商家|商户|付款给|支付给|扫二维码付款给|向)(?:[:：]?)(.*)$"#)
    private static let paidLabels = ["实付金额", "实际支付", "实付款", "实付", "支付金额", "付款金额", "实收", "到账金额", "收款金额", "退款金额", "交易金额", "转账金额", "本次支付", "实扣"]
    private static let totals = ["合计", "总计", "总金额", "订单金额", "应付", "金额"]
    private static let incomeWords = ["收到退款", "退款成功", "退款到账", "收款成功", "收钱成功", "到账金额", "收款金额", "已收款", "收入", "转账收款", "转入成功", "工资到账"]
    private static let expenseWords = ["支付成功", "付款成功", "交易成功", "已支付", "已付款", "已完成", "扫码付款", "转账成功", "支出", "消费成功", "扣款成功", "实付", "实际支付", "实扣"]

    private static func normalized(_ observations: [ReceiptLine]) -> [ReceiptLine] {
        observations.compactMap { input -> ReceiptLine? in
            let text = input.text.folding(options: .widthInsensitive, locale: Locale(identifier: "zh_CN"))
                .replacingOccurrences(of: "￥", with: "¥").replacingOccurrences(of: "−", with: "-")
                .replacingOccurrences(of: "–", with: "-").replacingOccurrences(of: "—", with: "-")
                .replacingOccurrences(of: #"(\d)\s+(?=\d{1,2}\s*:)"#, with: "$1T", options: .regularExpression)
                // Preserve a separator between a numeric amount and a following date.
                .replacingOccurrences(of: #"(?<!\d)\s+|\s+(?!(?:20\d{2}[年./-])?\d{1,2}[月./-]\d{1,2})"#,
                                      with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : ReceiptLine(text: text, confidence: input.confidence, brokenAmount: input.brokenAmount)
        }
    }

    static func parse(_ observations: [ReceiptLine], now: Date = Date()) -> ReceiptDraft {
        let lines = normalized(observations)
        let texts = lines.map(\.text)
        let fullText = texts.joined(separator: "\n")
        if fullText.hasAny(["薪资查询", "工资查询", "薪资单", "工资单"]),
           !fullText.hasAny(expenseWords + incomeWords) {
            return salaryDraft(observations, text: fullText, now: now)
        }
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
        let date = transactionDate(texts, now: now)
        let needsDate = fullText.hasAny(["美团", "转账", "时间", "日期"]) ||
            texts.contains { timestamp(in: $0, next: nil, now: now) != nil }
        var entry = LedgerEntry()
        entry.cents = amount?.cents ?? 0
        entry.date = date ?? now
        entry.direction = income ? .income : .expense
        entry.merchant = merchant
        entry.category = Category.infer(from: merchant, details: texts, direction: entry.direction)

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
        } else if (date == nil && needsDate) || entry.date > now.addingTimeInterval(300) {
            reason = "交易时间不确定，请核对日期。"
        } else {
            reason = nil
        }
        return ReceiptDraft(entry: entry, reviewReason: reason)
    }

    private static let salaryPeriod = try! NSRegularExpression(pattern: #"(20\d{2})年(\d{1,2})月(?!\d{1,2}日)"#)
    private static let salaryPrice = try! NSRegularExpression(pattern:
        #"^(?:实发工资|实发金额|实发薪资|实发)?[:：]?\+?[¥￥]?((?:\d{1,9}|\d{1,3}(?:,\d{3}){1,2})\.\d{2})元?$"#)

    private static func salaryDraft(_ observations: [ReceiptLine], text: String, now: Date) -> ReceiptDraft {
        var entry = LedgerEntry(direction: .income, category: .salary, date: now)
        var periods: [(year: Int, month: Int, confidence: Float)] = []
        var values: [(cents: Int64, confidence: Float)] = []
        for line in observations {
            // Vision joins the amount and month selector on one row. Remove the month
            // before normalizing spacing so its year cannot become part of the amount.
            let row = line.text.folding(options: .widthInsensitive, locale: Locale(identifier: "zh_CN"))
                .filter { !$0.isWhitespace }
            let range = NSRange(row.startIndex..., in: row)
            for match in salaryPeriod.matches(in: row, range: range) {
                if let year = Int(row.substring(match, 1)), let month = Int(row.substring(match, 2)) {
                    periods.append((year, month, line.confidence))
                }
            }
            let value = salaryPeriod.stringByReplacingMatches(in: row, range: range, withTemplate: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "~～^⌃∨∧﹀︿▼▲•"))
            if !line.brokenAmount,
               let match = salaryPrice.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
               let cents = Money.cents(value.substring(match, 1)) {
                values.append((cents, line.confidence))
            }
        }
        if values.count == 1 { entry.cents = values[0].cents }
        let calendar = Calendar.ledger
        guard periods.count == 1, let period = periods.first, (1...12).contains(period.month),
              let tenth = calendar.date(from: DateComponents(year: period.year, month: period.month, day: 10)),
              let payday = calendar.date(byAdding: .month, value: 1, to: tenth) else {
            return ReceiptDraft(entry: entry, reviewReason: "未能确定工资所属月份，请核对发薪日期。")
        }
        entry.date = payday
        entry.note = "\(period.year)年\(period.month)月工资"
        let reason: String?
        if text.uppercased().hasAny(["$", "€", "£", "USD", "HKD", "JPY", "港币", "美元", "日元", "欧元"]) {
            entry.cents = 0
            reason = "图片中可能有外币。账本使用人民币，请换算后填写。"
        } else if values.count != 1 || text.hasAny(["应发", "扣款", "个税", "社保", "公积金"]) {
            reason = "请对照工资单核对实发金额。"
        } else if min(period.confidence, values[0].confidence) < 0.5 {
            reason = "工资金额或月份识别不清，请核对后保存。"
        } else if payday > now || text.hasAny(["未发放", "待发放", "发放失败", "已撤销", "处理中"]) {
            reason = "工资可能尚未发放，请核对发薪日期。"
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

    // Vision may split a field label, its date and the clock across adjacent lines.
    private static let dateLabels = [
        ["转账时间", "转账日期", "转账发起时间"],
        ["付款时间", "支付时间", "交易时间", "交易日期", "支付日期", "付款日期"],
        ["收款时间", "到账时间", "收款日期", "到账日期"],
        ["下单时间", "下单日期", "订单时间", "创建时间"]
    ]
    private static let clock = try! NSRegularExpression(pattern:
        #"^(?:上午|下午|晚上|凌晨|中午)?\d{1,2}:\d{2}(?::\d{2})?$"#)
    private static let monthHeader = try! NSRegularExpression(pattern: #"^(20\d{2})年(\d{1,2})月(?:账单)?$"#)

    private struct Timestamp {
        let value: Date?
        let range: Range<String.Index>
    }

    private static func timestamp(in text: String, next: String?, now: Date, header: String? = nil) -> Timestamp? {
        guard let match = date.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range, in: text) else { return nil }
        let raw = text.substring(match, 0)
        // A bare decimal such as 12.50 is an amount, never a month and day.
        if raw.contains("."), match.range(at: 1).location == NSNotFound, !raw.contains(":") { return nil }
        if match.range(at: 5).location == NSNotFound, let next, next.matches(clock) {
            let combined = timestamp(in: raw + "T" + next, next: nil, now: now, header: header)
            return Timestamp(value: combined?.value, range: range)
        }

        let calendar = Calendar.ledger
        func part(_ index: Int) -> Int { Int(text.substring(match, index)) ?? 0 }
        let month = part(2), day = part(3)
        var year = part(1)
        if year == 0, let header,
           let monthMatch = monthHeader.firstMatch(in: header, range: NSRange(header.startIndex..., in: header)),
           Int(header.substring(monthMatch, 2)) == month {
            year = Int(header.substring(monthMatch, 1)) ?? 0
        }
        if year == 0 {
            let today = calendar.dateComponents([.year, .month, .day], from: now)
            let later = (month, day) > (today.month ?? 0, today.day ?? 0)
            year = (today.year ?? 0) - (later ? 1 : 0)
        }
        var hour = part(5)
        switch text.substring(match, 4) {
        case "下午", "晚上", "中午": if hour < 12 { hour += 12 }
        case "上午", "凌晨": if hour == 12 { hour = 0 }
        default: break
        }
        let components = DateComponents(year: year, month: month, day: day,
                                        hour: hour, minute: part(6), second: part(7))
        guard let value = calendar.date(from: components), calendar.date(value, matchesComponents: components) else {
            return Timestamp(value: nil, range: range)
        }
        return Timestamp(value: value, range: range)
    }

    private static func transactionDate(_ texts: [String], now: Date) -> Date? {
        var header: String?
        var best: Timestamp?
        var priority = Int.max
        for (index, text) in texts.enumerated() {
            if text.matches(monthHeader) { header = text; continue }
            guard let stamp = timestamp(in: text, next: texts.dropFirst(index + 1).first, now: now, header: header) else { continue }
            let previous = index > 0 ? texts[index - 1] : ""
            let label = stamp.range.lowerBound == text.startIndex ? previous : text
            if label.hasAny(["有效期", "预计送达", "送达时间", "配送时间", "过期时间", "截止时间"]) { continue }
            let rank = dateLabels.firstIndex { label.hasAny($0) } ?? dateLabels.count
            if rank < priority {
                best = stamp
                priority = rank
            }
        }
        return best?.value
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
            validName(text) && !text.hasAny(["优惠", "红包抵扣", "立减", "支付渠道", "支付工具"]) &&
                text.hasAny(["店", "超市", "便利", "商行", "咖啡", "餐厅", "面馆", "地铁", "出行", "公司",
                             "食堂", "茶饮", "饭馆", "药房", "麦当劳", "肯德基", "星巴克", "美团", "京东",
                             "饿了么", "拼多多", "淘宝", "中铁网络", "深圳通", "蜜雪冰城", "微信红包"])
        } ?? ""
    }

    private static func validName(_ name: String) -> Bool {
        (2...40).contains(name.count) && name.contains(where: \.isLetter) &&
        !name.hasAny(["¥", "金额", "时间", "方式", "单号", "订单", "服务", "状态", "成功", "商户号", "详情", "支付凭证", ":"])
    }
}

extension ReceiptParser {
    private static let clockInRow = try! NSRegularExpression(pattern: #"\d{1,2}:\d{2}"#)
    private static let signedPrice = try! NSRegularExpression(pattern:
        #"(?:¥([+-])|([+-])¥?)((?:\d{1,3}(?:,\d{3}){1,2}|\d{1,9})(?:\.\d{1,2})?)元?$"#)

    /// Pair a signed amount with its own date, stopping before the next payment.
    /// Multiple prices alone (e.g. an order and its discount) are not a statement.
    static func parseList(_ observations: [ReceiptLine], now: Date = Date(), longImage: Bool = false) -> [ReceiptDraft] {
        let lines = normalized(observations)
        var header: String?
        var stamps: [Timestamp?] = []
        var payments: [(start: Int, index: Int, entry: LedgerEntry)] = []
        for (index, line) in lines.enumerated() {
            let text = line.text
            if text.matches(monthHeader) { header = text }
            let stamp = timestamp(in: text, next: lines.dropFirst(index + 1).first?.text, now: now, header: header)
            stamps.append(stamp)
            // Dates may share the amount line or include a trailing "-DD" that looks like a debit.
            var content = text
            if let stamp {
                content.removeSubrange(stamp.range)
                content = content.trimmingCharacters(in: .whitespaces)
            }
            guard let match = signedPrice.firstMatch(in: content, range: NSRange(content.startIndex..., in: content)),
                  let amountRange = Range(match.range, in: content),
                  let cents = Money.cents(content.substring(match, 3)) else { continue }
            var start = index
            var name = String(content[..<amountRange.lowerBound])
            if name.isEmpty, index > 0 {
                let previous = lines[index - 1].text
                if payments.last?.index != index - 1, !previous.matches(signedPrice), stamps[index - 1] == nil {
                    name = previous
                    start = index - 1
                }
            }
            guard !name.hasAny(["合计", "总计", "余额", "总收入", "总支出", "优惠", "原价", "实付金额", "订单金额"]),
                  !name.uppercased().hasAny(["$", "€", "£", "USD", "HKD", "JPY", "港币", "美元", "日元", "欧元"]) else { continue }
            let sign = content.substring(match, 1) + content.substring(match, 2)
            let entry = LedgerEntry(direction: sign == "+" ? .income : .expense, cents: cents,
                                    merchant: name, date: now)
            payments.append((start, index, entry))
        }
        guard payments.count >= 2 else { return [] }
        var hasDate = false
        var drafts: [ReceiptDraft] = []
        var seen = Set<String>()
        for (position, payment) in payments.enumerated() {
            let index = payment.index
            let end = payments.dropFirst(position + 1).first?.start ?? lines.count
            let dateIndex = (index..<end).first { stamps[$0] != nil }
            if dateIndex != nil { hasDate = true }
            let date = dateIndex.flatMap { stamps[$0]?.value }
            var entry = payment.entry
            // Use only this row's description, never the next merchant on a split amount line.
            let details = lines[(index + 1)..<end].map(\.text)
            entry.category = Category.infer(from: entry.merchant, details: details, direction: entry.direction)
            entry.date = date ?? now
            var reason: String?
            if lines[index].brokenAmount {
                entry.cents = 0
                reason = "金额的小数点不清晰，请对照原图填写"
            } else if date == nil || entry.date > now.addingTimeInterval(300) {
                reason = "请核对交易时间"
            } else if entry.merchant.hasAny(["失败", "关闭", "取消", "待付款", "未支付", "退款中", "处理中", "待收款", "已退回", "撤销"]) {
                reason = "请确认交易是否完成"
            } else if entry.merchant.isEmpty || lines[index].confidence < 0.5 || lines[dateIndex ?? index].confidence < 0.5 {
                reason = "请对照原图核对"
            }
            if longImage, let dateIndex {
                let key = "\(entry.date.timeIntervalSince1970)|\(entry.signedAmount)|\(entry.merchant)"
                if !seen.insert(key).inserted {
                    reason = "长图中有相同时间、商家和金额，请确认是否重复"
                } else if !lines[dateIndex..<end].contains(where: { $0.text.matches(Self.clockInRow) }) {
                    reason = "未读清交易时间，请对照原图核对"
                }
            }
            drafts.append(ReceiptDraft(entry: entry, reviewReason: reason))
        }
        return hasDate ? drafts : []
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
