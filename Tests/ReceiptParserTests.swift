import XCTest
@testable import SimpleBookkeeping

final class ReceiptParserTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func parse(_ text: String) -> ReceiptDraft {
        ReceiptParser.parse(text.components(separatedBy: "\n").map { ReceiptLine(text: $0) }, now: now)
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
