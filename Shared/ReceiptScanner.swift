import CryptoKit
import ImageIO
import UIKit
import UniformTypeIdentifiers
import Vision

struct Review {
    let entry: LedgerEntry
    let reason: String
    let preview: UIImage?
}

enum ImportResult {
    case recorded(LedgerEntry)
    case duplicate(LedgerEntry)
    case review(Review)
}

enum ReceiptScanner {
    /// Read temporary provider URLs inside the callback, before the provider removes them.
    static func imageData(from provider: NSItemProvider) async throws -> Data {
        let type = provider.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .image) == true }
            ?? UTType.image.identifier
        let fileData: Data? = await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
                let data = url.flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }
                continuation.resume(returning: data)
            }
        }
        if let fileData, !fileData.isEmpty { return fileData }
        return try await withCheckedThrowingContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
                if let data, !data.isEmpty { continuation.resume(returning: data) }
                else { continuation.resume(throwing: LedgerError.unreadableImage) }
            }
        }
    }

    static func importImage(_ data: Data, store: LedgerStore = .shared) async throws -> ImportResult {
        let key = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        if let existing = try await store.existing(fingerprint: key) { return .duplicate(existing) }
        try Task.checkCancellation()
        let image = try thumbnail(data)
        var draft: ReceiptDraft
        do {
            draft = ReceiptParser.parse(try readText(image))
        } catch {
            draft = ReceiptDraft(entry: LedgerEntry(), reviewReason: LedgerError.recognitionFailed.localizedDescription)
        }
        draft.entry.fingerprint = key
        try Task.checkCancellation()
        if draft.canSaveAutomatically {
            switch try await store.save(draft.entry, automatic: true) {
            case .saved(let entry): return .recorded(entry)
            case .duplicate(let entry): return .duplicate(entry)
            case .similar: draft.reviewReason = "当天已有相似的记录。如果是另一笔交易，再点保存。"
            }
        }
        return .review(Review(entry: draft.entry, reason: draft.reviewReason ?? "请核对这笔账单。",
                              preview: UIImage(cgImage: image)))
    }

    private static func thumbnail(_ data: Data) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { throw LedgerError.unreadableImage }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(2048, max(width, height)),
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw LedgerError.unreadableImage
        }
        return image
    }

    private static func readText(_ image: CGImage) throws -> [ReceiptLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.customWords = ["实付金额", "交易时间", "付款成功", "微信支付", "支付宝", "商户全称"]
        try VNImageRequestHandler(cgImage: image).perform([request])
        let observations = (request.results ?? []).sorted { $0.boundingBox.midY > $1.boundingBox.midY }
        // Vision may return the label and right-aligned value as separate blocks.
        var rows: [[VNRecognizedTextObservation]] = []
        for item in observations {
            if let anchor = rows.last?.first?.boundingBox,
               abs(anchor.midY - item.boundingBox.midY) < min(anchor.height, item.boundingBox.height) * 0.55 {
                rows[rows.count - 1].append(item)
            } else {
                rows.append([item])
            }
        }
        return rows.compactMap { row in
            let pieces = row.sorted { $0.boundingBox.minX < $1.boundingBox.minX }.compactMap { $0.topCandidates(1).first }
            guard let confidence = pieces.map(\.confidence).min() else { return nil }
            return ReceiptLine(text: pieces.map(\.string).joined(separator: " "), confidence: confidence)
        }
    }
}
