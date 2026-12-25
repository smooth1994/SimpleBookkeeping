import XCTest
@testable import SimpleBookkeeping

final class ReceiptParserTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func parse(_ text: String) -> ReceiptDraft {
        ReceiptParser.parse(text.components(separatedBy: "\n").map { ReceiptLine(text: $0) }, now: now)
    }

    func testSalaryScreenshotUsesNextMonthTenthAsPaymentDate() {
        let draft = parse("薪资查询\n示例\n12345.67\n2026年6月")
        XCTAssertNil(draft.reviewReason)
        XCTAssertEqual(draft.entry.cents, 1_234_567)
        XCTAssertEqual(draft.entry.direction, .income)
        XCTAssertEqual(draft.entry.category, .salary)
        XCTAssertTrue(draft.entry.merchant.isEmpty)
        XCTAssertEqual(draft.entry.note, "2026年6月工资")
        XCTAssertEqual(Calendar.ledger.dateComponents([.year, .month, .day], from: draft.entry.date),
                       DateComponents(year: 2026, month: 7, day: 10))
    }

    func testSalaryAmountAndMonthOnOneLineAndDecemberRollover() {
        let draft = parse("11:31 74\n〈 薪资查询 •\n￥12,345.67 2025年12月～")
        XCTAssertNil(draft.reviewReason)
        XCTAssertEqual(draft.entry.cents, 1_234_567)
        XCTAssertEqual(draft.entry.note, "2025年12月工资")
        XCTAssertEqual(draft.entry.date, Calendar.ledger.date(from: DateComponents(year: 2026, month: 1, day: 10)))
        let uncertain = ReceiptParser.parse([ReceiptLine(text: "薪资查询"),
            ReceiptLine(text: "12345.67 2026年6月～", confidence: 0.3)], now: now)
        XCTAssertNotNil(uncertain.reviewReason)
        XCTAssertEqual(uncertain.entry.cents, 1_234_567)
        XCTAssertEqual(uncertain.entry.date, Calendar.ledger.date(from: DateComponents(year: 2026, month: 7, day: 10)))
    }

    func testUnclearSalaryAndOrdinaryReceipt() {
        for row in ["12345.67", "2025年13月\n12345.67", "2025年6月\n2025年7月\n12345.67",
                    "2025年6月\n100.00\n200.00", "2025年6月\n零", "2099年12月\n1000.00",
                    "2025年6月\n待发放\n1000.00", "2025年6月\n$123.45"] {
            XCTAssertNotNil(parse("薪资查询\n" + row).reviewReason, row)
        }
        let receipt = parse("支付成功\n商品：工资单打印\n实付金额 ¥2.00\n付款时间 2025-01-19")
        XCTAssertEqual(receipt.entry.direction, .expense)
        XCTAssertEqual(receipt.entry.cents, 200)
        XCTAssertEqual(receipt.entry.date, Calendar.ledger.date(from: DateComponents(year: 2025, month: 1, day: 19)))
    }

    func testPriceWithDiscountAndBalance() {
        let draft = parse("支付成功\n商户名称：松间咖啡\n订单金额 ¥39.00\n优惠 ¥8.00\n实付金额 ￥31.00\n余额 200.00元\n支付时间 2026-05-13 15:19:09\n商户单号123456789012345678")
        XCTAssertNil(draft.reviewReason)
        XCTAssertEqual(draft.entry.cents, 3100)
        XCTAssertEqual(draft.entry.merchant, "松间咖啡")
        XCTAssertEqual(draft.entry.category, .dining)
        XCTAssertEqual(draft.entry.direction, .expense)
        XCTAssertEqual(Calendar.ledger.component(.hour, from: draft.entry.date), 15)
        XCTAssertEqual(Calendar.ledger.component(.day, from: draft.entry.date), 13)
    }

    func testSignedPaymentAndSplitLabels() {
        let draft = parse("微信支付\n春日便利店\n- 28.60\n当前状态 支付成功\n支付时间 2025年3月2日 08:09\n交易单号 123457800")
        XCTAssertNil(draft.reviewReason)
        XCTAssertEqual(draft.entry.cents, 2860)
        XCTAssertEqual(draft.entry.category, .shopping)
        XCTAssertEqual(draft.entry.merchant, "春日便利店")
        XCTAssertEqual(Calendar.ledger.component(.minute, from: draft.entry.date), 9)
        let split = parse("付款成功\n商家\n红枫面馆\n实付\n¥ 30\n原价 ¥36")
        XCTAssertNil(split.reviewReason)
        XCTAssertEqual(split.entry.merchant, "红枫面馆")
        XCTAssertEqual(split.entry.cents, 3000)
        XCTAssertEqual(split.entry.date, now)
    }

    func testIncomeAndRefund() {
        let income = parse("收款成功\n+¥1,200.50\n付款方：小林\n收款时间 2025/12/28 13:34:56")
        XCTAssertNil(income.reviewReason)
        XCTAssertEqual(income.entry.direction, .income)
        XCTAssertEqual(income.entry.cents, 120050)
        let refund = parse("退款成功\n退款金额 52.80元\n原价 100.00元")
        XCTAssertNil(refund.reviewReason)
        XCTAssertEqual(refund.entry.category, .refund)
        XCTAssertEqual(refund.entry.direction, .income)
    }

    func testAmbiguousOrInvalidReceiptsNeverAutoSave() {
        let cases = ["", "余额 290.50元", "订单号：103456781233456", "支付成功\n2026-05-05 19:11:03",
                     "支付成功\n¥ 89.00\n¥ 79.00", "支付失败\n支付金额 ¥12.00", "付款成功\n退款成功\n¥12.00",
                     "交易关闭\n-¥98.00", "未支付\n实付 ¥98.00", "支付成功\n¥12.345", "实付 ¥0.00",
                     "实付 ¥33.00\n付款时间 2025-02-30 10:00", "交易成功\n$10.00", "订单金额 ¥8.00"]
        for text in cases { XCTAssertNotNil(parse(text).reviewReason, text) }
    }

    func testUnpaidAmountAndNonReceiptNeverAutoSave() {
        XCTAssertNotNil(parse("支付成功\n订单金额¥52.00\n实付金额￥0.00").reviewReason)
        XCTAssertNotNil(parse("气温变化\n-12.00").reviewReason)
        XCTAssertNotNil(parse("商品优惠\n-¥20.00").reviewReason)
        let payment = parse("付款成功\n实付金额：28.50")
        XCTAssertNil(payment.reviewReason)
        XCTAssertEqual(payment.entry.cents, 2850)
    }

    func testUncertainOCRNeedsReview() {
        let input = [ReceiptLine(text: "支付成功"), ReceiptLine(text: "¥98.00", confidence: 0.38)]
        XCTAssertNotNil(ReceiptParser.parse(input).reviewReason)
    }

    func testCurrencyRoundTripAndInvalidInput() {
        for amount: Int64 in [1, 9, 10, 100, 12345, 100001, 1000000000, 99999999999] {
            XCTAssertEqual(Money.cents(Money.string(amount)), amount)
            XCTAssertEqual(Money.cents(Money.string(amount, grouped: false)), amount)
        }
        for input in ["0", "-1", "", "1,2", "99.999", "xyz", "9999999999", "¥21"] {
            XCTAssertNil(Money.cents(input), input)
        }
    }
}

extension ReceiptParserTests {
    func testMultiplePaymentsAndInferredYear() throws {
        let january = try XCTUnwrap(Calendar.ledger.date(from: DateComponents(year: 2027, month: 1, day: 1)))
        let lines = ["城市地铁 −3.00", "12月23日 19:25", "街角烧腊店 -15.00", "12月23日18:46",
                     "街角烧腊店", "-6.00", "12月23日 09:00", "轨道交通有限… -3.00", "12月23日 08:53"]
        let drafts = ReceiptParser.parseList(lines.map { ReceiptLine(text: $0) }, now: january)
        let entries = drafts.map(\.entry)
        XCTAssertEqual(entries.map(\.cents), [300, 1500, 600, 300])
        XCTAssertEqual(entries.map(\.category), [.transit, .dining, .dining, .transit])
        XCTAssertEqual(entries.map { Calendar.ledger.component(.hour, from: $0.date) }, [19, 18, 9, 8])
        XCTAssertEqual(entries.map { Calendar.ledger.component(.minute, from: $0.date) }, [25, 46, 0, 53])
        XCTAssertTrue(drafts.allSatisfy { $0.reviewReason == nil })
        let day = try XCTUnwrap(LedgerDay.group(entries).first)
        XCTAssertTrue(Calendar.ledger.date(day.date, matchesComponents: DateComponents(year: 2026, month: 12, day: 23)))
        XCTAssertEqual(day.totals.expense, 2700)
        XCTAssertEqual(day.totals.income, 0)
    }

    func testStatementTotalsAcrossMidnight() {
        let lines = ["月账单", "支出合计 -30.50", "工资到账 +￥1,200.50", "2025年5月2日 00:01",
                     "松间咖啡 -30.50", "2025-05-02 00:00", "小林 ￥+25.00", "2025年5月1日 23:59"]
        let entries = ReceiptParser.parseList(lines.map { ReceiptLine(text: $0) }, now: now).map(\.entry)
        let days = LedgerDay.group(entries)
        XCTAssertEqual(days.map(\.totals.income), [120050, 2500])
        XCTAssertEqual(days.map(\.totals.expense), [3050, 0])
        XCTAssertEqual(LedgerTotals(entries).income, 122550)
        XCTAssertEqual(entries.first?.category, .salary)
    }

    func testStatementNeedsTimedRowsAndFlagsUncertainty() {
        for rows in [["订单金额 -50.00", "优惠 -10.00", "实付金额 -40.00", "2025年5月3日 10:00"],
                     ["支付成功", "-88.00", "-77.00"]] {
            XCTAssertTrue(ReceiptParser.parseList(rows.map { ReceiptLine(text: $0) }, now: now).isEmpty)
        }
        let rows = ["地铁 -3.00", "2月30日 09:10", "小店 -1.00", "2月1日 10:10", "交易失败 -3.00", "2月1日 09:00"]
        var lines = rows.map { ReceiptLine(text: $0) }
        lines[2].confidence = 0.2
        let drafts = ReceiptParser.parseList(lines, now: now)
        XCTAssertEqual(drafts.count, 3)
        XCTAssertTrue(drafts.allSatisfy { $0.reviewReason != nil })
    }
}

extension ReceiptParserTests {
    func testMeituanUsesPaymentDateBeforeOrderAndDeliveryDates() throws {
        let draft = parse("""
        美团外卖
        支付成功
        实付金额 ¥21.80
        下单时间 2026年12月21日 23:58
        预计送达 12月22日 00:40
        支付时间
        12月22日（周二）
        凌晨12:03
        """)
        XCTAssertNil(draft.reviewReason)
        XCTAssertEqual(draft.entry.cents, 2180)
        XCTAssertEqual(draft.entry.date, Calendar.ledger.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 0, minute: 3)))
        let onlyOrder = parse("美团\n实付 ¥18.80\n下单时间 12-09 09:16")
        XCTAssertEqual(onlyOrder.entry.date, Calendar.ledger.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 9, minute: 16)))
    }

    func testTransferUsesTransferDateEvenWhenReceivedNextDay() {
        let draft = parse("转账成功\n转账金额 ¥30.00\n收款时间 2025/08/09 00:05:00\n转账时间 2025年8月8日 下午11：57：03")
        XCTAssertNil(draft.reviewReason)
        XCTAssertEqual(draft.entry.date, Calendar.ledger.date(from: DateComponents(year: 2025, month: 8, day: 8, hour: 23, minute: 57, second: 3)))
        let received = parse("转账收款\n+¥3.20\n到账时间 12月20日 07:35")
        XCTAssertEqual(received.entry.direction, .income)
        XCTAssertEqual(received.entry.date, Calendar.ledger.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 7, minute: 35)))
        XCTAssertNotNil(parse("美团\n实付 ¥12.20").reviewReason)
        XCTAssertNotNil(parse("转账成功\n-¥10.00\n转账时间 02月30日 11:00").reviewReason)
    }

    func testMeituanAndTransferDatesStayWithTheirOwnRows() {
        let rows = ["2025年12月", "美团 -20.00", "餐饮", "12月22日 19:35 商家消费",
                    "转账 +35.00", "已收款 12月21日 12:45", "美团 12月20日 08:22 -9.00",
                    "转账给小林 -10.00", "2025-12-19", "21:18"]
        let drafts = ReceiptParser.parseList(rows.map { ReceiptLine(text: $0) }, now: now)
        let entries = drafts.map(\.entry)
        XCTAssertEqual(entries.map(\.cents), [2000, 3500, 900, 1000])
        XCTAssertEqual(entries.map { Calendar.ledger.component(.day, from: $0.date) }, [22, 21, 20, 19])
        XCTAssertEqual(entries.map { Calendar.ledger.component(.hour, from: $0.date) }, [19, 12, 8, 21])
        XCTAssertTrue(entries.allSatisfy { Calendar.ledger.component(.year, from: $0.date) == 2025 })
        XCTAssertTrue(drafts.allSatisfy { $0.reviewReason == nil })
        XCTAssertEqual(LedgerDay.group(entries).map(\.totals.income), [0, 3500, 0, 0])
    }

    func testInlineAndMissingDatesDoNotShiftBetweenRows() {
        let rows = ["美团 -12.00 12月21日 20:05", "转账 -15.00", "美团 +5.00", "12月18日 09:55"]
        let drafts = ReceiptParser.parseList(rows.map { ReceiptLine(text: $0) }, now: now)
        XCTAssertEqual(drafts.map(\.entry.cents), [1200, 1500, 500])
        XCTAssertEqual(drafts.map { Calendar.ledger.component(.day, from: $0.entry.date) }, [21, Calendar.ledger.component(.day, from: now), 18])
        XCTAssertEqual(drafts.map { $0.reviewReason == nil }, [true, false, true])
    }
}

extension ReceiptParserTests {
    func testCommonMerchantsAndPaymentPurposes() {
        let examples: [(SimpleBookkeeping.Category, [String])] = [
            (.dining, ["美团平台商户", "美团", "饿了么", "深圳市龙华区炙禾东北烧烤店", "沙县小吃", "霸王茶姬", "ＫＦＣ", "LUCKIN COFFEE"]),
            (.shopping, ["京东商城平台商户", "山姆会员商店", "美团优选", "美团闪购", "盒马鲜生", "美宜佳"]),
            (.transit, ["中铁网络", "深圳通", "美 团 单 车", "深圳市十二号线轨道交通有限…", "高德打车", "哈啰骑行"]),
            (.health, ["美团买药", "京东健康", "海王星辰"]),
            (.daily, ["顺丰速运", "南方电网", "话费充值", "中国移动"]),
            (.leisure, ["腾讯视频会员", "万达影城"]),
            (.lodging, ["美团酒店", "亚朵酒店"]),
            (.education, ["新华书店", "培训费"]),
            (.transfer, ["转账", "转账给小林", "微信转账"]),
            (.redPacket, ["微信红包", "群红包"]),
            (.other, ["微信支付", "扫码付款", "财付通", "王先生", ""])
        ]
        for (category, merchants) in examples {
            for merchant in merchants {
                XCTAssertEqual(SimpleBookkeeping.Category.infer(from: merchant, direction: .expense), category, merchant)
            }
        }
    }

    func testClassificationUsesSpecificContextAndIgnoresPaymentMetadata() {
        let cases: [(String, SimpleBookkeeping.Category)] = [
            ("美团平台商户\n商品说明 单车骑行", .transit),
            ("美团平台商户\n商品 美团买药", .health),
            ("美团外卖\n红包抵扣 2元", .dining),
            ("商户名称 街角咖啡\n支付方式 京东白条", .dining),
            ("商户名称 小林\n支付方式 京东白条\n订单号 123061688", .other),
            ("转账给小林\n转账说明 房租", .daily),
            ("商户名称 青松\n商品说明 学费", .education)
        ]
        for (text, category) in cases {
            let draft = parse("支付成功\n实付金额 ¥23.50\n\(text)\n交易时间 2025年6月2日 10:30")
            XCTAssertEqual(draft.entry.category, category, text)
            XCTAssertEqual(draft.entry.cents, 2350)
            XCTAssertEqual(draft.entry.direction, .expense)
        }
        XCTAssertEqual(parse("退款成功\n商户名称 美团外卖\n退款金额 ¥19.00").entry.category, .refund)
        XCTAssertEqual(parse("工资到账\n转账收款\n+¥100.00").entry.category, .salary)
    }

    func testStatementDescriptionsAreIsolatedEvenWithSplitMerchantAndPrice() {
        let rows = ["美团平台商户 -3.00", "单车骑行", "12月23日 20:00", "个人收款 -5.00", "12月23日 19:00",
                    "中铁网络", "-50.00", "12月23日 18:00", "微信红包 +8.00", "12月23日 17:00",
                    "转账给小林 -1200.00", "备注：房租", "12月23日 16:00"]
        let entries = ReceiptParser.parseList(rows.map { ReceiptLine(text: $0) }, now: now).map(\.entry)
        XCTAssertEqual(entries.map(\.category), [.transit, .other, .transit, .redPacket, .daily])
        XCTAssertEqual(entries.map(\.direction), [.expense, .expense, .expense, .income, .expense])
        XCTAssertEqual(entries.map(\.cents), [300, 500, 5000, 800, 120000])
    }
}

extension ReceiptParserTests {
    func testLongStatementFlagsRepeatedAndDamagedRows() {
        let rows = ["地铁 -3.00", "11月30日 19:14", "地铁 -3.00", "11月30日 19:14",
                    "地铁 -3.00", "11月30日 08:53", "商家 -32 00", "11月29日 18:05",
                    "中铁网络 -310.00", "11月28日 14:28 已退款(¥72.00)", "中铁网络-退款 +72.00", "11月28日 14:38",
                    "早餐 -6.00", "11月27日 09:0"]
        var lines = rows.map { ReceiptLine(text: $0) }
        lines[6].brokenAmount = true
        let drafts = ReceiptParser.parseList(lines, now: now, longImage: true)
        XCTAssertEqual(drafts.map(\.entry.cents), [300, 300, 300, 0, 31000, 7200, 600])
        XCTAssertEqual(drafts.map { $0.reviewReason != nil }, [false, true, false, true, false, false, true])
        XCTAssertEqual(drafts.last(where: { $0.entry.direction == .income })?.entry.category, .refund)
    }
}
