import XCTest
import UIKit
@testable import SimpleBookkeeping

final class LedgerStoreTests: XCTestCase {
    private var folder: URL!
    private var file: URL { folder.appendingPathComponent("test.sqlite3") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    func testCrossConnectionDeduplicationAndCorrection() async throws {
        let app = LedgerStore(file: file), share = LedgerStore(file: file)
        let entry = LedgerEntry(cents: 1800, merchant: "松间咖啡", fingerprint: "image A")
        _ = try await app.entries(in: entry.date)
        _ = try await share.entries(in: entry.date)
        var second = entry
        second.id = UUID()
        let another = second
        async let firstResult = app.save(entry, automatic: true)
        async let secondResult = share.save(another, automatic: true)
        let results = try await [firstResult, secondResult]
        XCTAssertEqual(results.filter { if case .duplicate = $0 { return true }; return false }.count, 1)
        let loaded = try await share.entries(in: entry.date)
        XCTAssertEqual(loaded.count, 1)
        var latest = try XCTUnwrap(loaded.first)
        latest.cents = 2300
        latest.date = try XCTUnwrap(Calendar.ledger.date(byAdding: .month, value: -1, to: entry.date))
        _ = try await app.save(latest, editing: true)
        let previousMonth = try await share.entries(in: latest.date)
        let thisMonth = try await share.entries(in: entry.date)
        XCTAssertEqual(previousMonth.first?.cents, 2300)
        XCTAssertTrue(thisMonth.isEmpty)
        try await share.delete(latest.id)
        let removed = try await app.existing(fingerprint: "image A")
        XCTAssertNil(removed)
    }

    func testSimilarAmountPromptsBeforeRecordingAgain() async throws {
        let store = LedgerStore(file: file)
        let first = LedgerEntry(cents: 600, fingerprint: "one")
        let next = LedgerEntry(cents: 600, fingerprint: "two")
        _ = try await store.save(first, automatic: true)
        guard case .similar = try await store.save(next, automatic: true) else { return XCTFail("新图同笔应提示") }
        _ = try await store.save(next)
        let entries = try await store.entries(in: first.date)
        XCTAssertEqual(entries.count, 2)
    }

    func testPhotoProviderAndVisionToDatabase() async throws {
        let store = LedgerStore(file: file)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 950, height: 1200), format: format)
        let image = renderer.image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 950, height: 1200))
            for (index, line) in ["支付成功", "实付金额  ¥ 38.50", "商户名称  松间咖啡", "交易时间  2025-05-03 12:31:02"].enumerated() {
                (line as NSString).draw(at: CGPoint(x: 60, y: 180 + 160 * index), withAttributes: [
                    .font: UIFont.systemFont(ofSize: index == 1 ? 62 : 48, weight: .medium), .foregroundColor: UIColor.black
                ])
            }
        }
        let provider = NSItemProvider(object: image)
        let data = try await ReceiptScanner.imageData(from: provider)
        let result = try await ReceiptScanner.importImage(data, store: store)
        guard case let .recorded(entry) = result else {
            if case let .review(review) = result { XCTFail("\(review.reason) \(review.entry)") }
            else { XCTFail("Unexpected duplicate") }
            return
        }
        XCTAssertEqual(entry.cents, 3850)
        XCTAssertEqual(entry.merchant, "松间咖啡")
        XCTAssertEqual(Calendar.ledger.component(.year, from: entry.date), 2025)
        let again = try await ReceiptScanner.importImage(data, store: LedgerStore(file: file))
        guard case .duplicate(let existing) = again else { return XCTFail("同一张图片不应重复入账") }
        XCTAssertEqual(entry.id, existing.id)
    }
}
