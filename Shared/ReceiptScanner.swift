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

struct BatchItem {
    var entry: LedgerEntry
    var reason: String?
    let recorded: Bool
    var selected: Bool
}

struct PhotoReview {
    var items: [BatchItem]
    // Retain compressed previews only for the lifetime of the review screen.
    let imageData: Data?
    var message: String?
    var preview: UIImage? { imageData.flatMap { UIImage(data: $0) } }
}

struct BatchReview {
    var photos: [PhotoReview]
    var items: [BatchItem] { photos.flatMap(\.items) }
}

enum ImportResult {
    case batch(BatchReview)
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

    private static func fingerprint(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func scan(_ data: Data) throws -> (drafts: [ReceiptDraft], image: UIImage) {
        let image = try thumbnail(data)
        let preview = UIImage(cgImage: image)
        guard let lines = try? readText(image) else {
            let draft = ReceiptDraft(entry: LedgerEntry(), reviewReason: LedgerError.recognitionFailed.localizedDescription)
            return ([draft], preview)
        }
        let list = ReceiptParser.parseList(lines)
        return (list.isEmpty ? [ReceiptParser.parse(lines)] : list, preview)
    }

    /// Scan sequentially so only one full-resolution provider image is needed at a time.
    /// Even confident single receipts stay as drafts until the entire selection is reviewed.
    static func reviewPhotos(_ providers: [NSItemProvider], store: LedgerStore = .shared,
                             progress: @MainActor (Int) -> Void) async throws -> BatchReview {
        var photos: [PhotoReview] = []
        var seen: [String: Int] = [:]
        for (index, provider) in providers.enumerated() {
            try Task.checkCancellation()
            await progress(index + 1)
            try Task.checkCancellation()
            do {
                let data = try await imageData(from: provider)
                try Task.checkCancellation()
                let key = fingerprint(data)
                if let previous = seen[key] {
                    photos.append(PhotoReview(items: [], imageData: nil, message: "与第 \(previous) 张相同，已跳过。"))
                    continue
                }
                let (drafts, preview) = try autoreleasepool {
                    let result = try scan(data)
                    return (result.drafts, result.image.jpegData(compressionQuality: 0.85))
                }
                var items = try await store.reviewBatch(drafts, imageKey: key)
                for row in items.indices where items[row].selected {
                    let entry = items[row].entry
                    let overlap = photos.contains { photo in
                        photo.items.contains { other in
                            let prior = other.entry
                            return prior.direction == entry.direction && prior.cents == entry.cents &&
                                prior.merchant == entry.merchant && abs(prior.date.timeIntervalSince(entry.date)) < 60
                        }
                    }
                    if overlap {
                        items[row].reason = "与其他图片中的账单相似"
                        items[row].selected = false
                    }
                }
                photos.append(PhotoReview(items: items, imageData: preview))
                seen[key] = index + 1
            } catch LedgerError.unreadableImage {
                photos.append(PhotoReview(items: [], imageData: nil, message: "图片读取失败，请重新选取。"))
            }
        }
        try Task.checkCancellation()
        guard photos.contains(where: { !$0.items.isEmpty }) else { throw LedgerError.unreadableImage }
        return BatchReview(photos: photos)
    }

    static func importImage(_ data: Data, store: LedgerStore = .shared) async throws -> ImportResult {
        let key = fingerprint(data)
        if let existing = try await store.existing(fingerprint: key) { return .duplicate(existing) }
        try Task.checkCancellation()
        let (drafts, image) = try scan(data)
        try Task.checkCancellation()
        if drafts.count > 1 {
            let items = try await store.reviewBatch(drafts, imageKey: key)
            let photo = PhotoReview(items: items, imageData: image.jpegData(compressionQuality: 0.85))
            return .batch(BatchReview(photos: [photo]))
        }
        var draft = drafts[0]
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
                              preview: image))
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
        // Tall, isolated glyphs at the far left of a statement are often payment logos.
        let observations = (request.results ?? []).filter { item in
            let box = item.boundingBox
            let height = box.height * CGFloat(image.height)
            let isLogo = box.maxX < 0.18 && height > CGFloat(image.width) * 0.06
            return !isLogo || item.topCandidates(1).first?.string.count != 1
        }.sorted { $0.boundingBox.midY > $1.boundingBox.midY }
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
