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

    private static func scan(_ data: Data, progress: ((Int, Int) -> Void)? = nil) throws -> (drafts: [ReceiptDraft], image: UIImage) {
        let image = try thumbnail(data)
        let preview = UIImage(cgImage: image)
        let long = image.height > image.width * 3
        let lines: [ReceiptLine]
        do {
            lines = long ? try readLongImage(image, progress: progress) : try readText(image).map(\.line)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let draft = ReceiptDraft(entry: LedgerEntry(), reviewReason: LedgerError.recognitionFailed.localizedDescription)
            return ([draft], preview)
        }
        try Task.checkCancellation()
        let list = ReceiptParser.parseList(lines, longImage: long)
        if !list.isEmpty { return (list, preview) }
        var single = ReceiptParser.parse(lines)
        if long {
            if lines.contains(where: \.brokenAmount) { single.entry.cents = 0 }
            single.reviewReason = "长图未识别出多笔明细，请对照原图核对。"
        }
        return ([single], preview)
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

    static func importImage(_ data: Data, store: LedgerStore = .shared,
                            progress: ((Int, Int) -> Void)? = nil) async throws -> ImportResult {
        let key = fingerprint(data)
        if let existing = try await store.existing(fingerprint: key) { return .duplicate(existing) }
        try Task.checkCancellation()
        let (drafts, image) = try scan(data, progress: progress)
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
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        let (w, h) = (5...8).contains(orientation) ? (height, width) : (width, height)
        guard w > 0, h > 0 else { throw LedgerError.unreadableImage }
        // For scrolling captures, budget decoded pixels instead of shrinking the entire
        // long edge to 2048. Upscaling and contrast adjustment happen one tile at a time.
        var limit = min(2048, max(w, h))
        if h > w * 3 {
            let ratio = Double(h) / Double(w)
            limit = min(h, 60000, Int(min(1200 * ratio, sqrt(8_000_000 * ratio))))
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: limit,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw LedgerError.unreadableImage
        }
        return image
    }

    private struct TextRow {
        var line: ReceiptLine
        var center: CGFloat
        var height: CGFloat
        var margin: CGFloat
    }

    private static func readLongImage(_ image: CGImage, progress: ((Int, Int) -> Void)?) throws -> [ReceiptLine] {
        let step = max(1, image.width * 14 / 10)
        let padding = image.width * 15 / 100
        let count = (image.height + step - 1) / step
        var rows: [TextRow] = []
        for index in 0..<count {
            try Task.checkCancellation()
            progress?(index + 1, count)
            let start = max(0, index * step - padding)
            let end = min(image.height, (index + 1) * step + padding)
            try autoreleasepool {
                let rect = CGRect(x: 0, y: start, width: image.width, height: end - start)
                guard let tile = image.cropping(to: rect) else { throw LedgerError.unreadableImage }
                let enlarged = try prepareTile(tile)
                let scale = CGFloat(tile.height) / CGFloat(enlarged.height)
                var recognized = try readText(enlarged, statement: true)
                // A faint timestamp sometimes loses one digit. Retry only those tiles
                // at higher contrast and replace only a matching, complete timestamp.
                let incomplete = recognized.indices.filter { index in
                    let text = recognized[index].line.text
                    return text.contains("月") && text.contains("日") &&
                        text.range(of: #"\d{1,2}[:：]\d{2}"#, options: .regularExpression) == nil
                }
                if !incomplete.isEmpty {
                    try Task.checkCancellation()
                    let retry = try prepareTile(tile, contrast: 3)
                    let alternatives = try readText(retry, statement: true)
                    for index in incomplete {
                        let row = recognized[index]
                        if let match = alternatives.first(where: {
                            abs($0.center - row.center) < row.height * 0.5 &&
                            $0.line.text.range(of: #"\d{1,2}月\d{1,2}日\s*\d{1,2}[:：]\d{2}"#, options: .regularExpression) != nil
                        }) {
                            recognized[index] = match
                        }
                    }
                }
                for var row in recognized {
                    row.center = CGFloat(start) + row.center * scale
                    row.height *= scale
                    row.margin *= scale
                    // Keep overlap on both sides of the seam, but discard partial edge glyphs.
                    if start > 0 && row.center < CGFloat(start + padding / 2) { continue }
                    if end < image.height && row.center >= CGFloat(end - padding / 2) { continue }
                    rows.append(row)
                }
            }
        }
        // Merge by original position, never by amount or merchant. A date and its
        // transaction can come from different tiles. Parse only after stitching.
        var stitched: [TextRow] = []
        for row in rows.sorted(by: { $0.center < $1.center }) {
            if let last = stitched.last, row.center - last.center < min(last.height, row.height) * 0.48 {
                if row.margin > last.margin { stitched[stitched.count - 1] = row }
            } else {
                stitched.append(row)
            }
        }
        // A scrolling screenshot itself may have a bad join: a full row, the
        // clipped top of the next row, then the same full row again.
        var result: [ReceiptLine] = []
        var i = 0
        while i < stitched.count {
            let row = stitched[i]
            if i + 4 < stitched.count,
               row.line.text == stitched[i + 3].line.text,
               stitched[i + 1].line.text.filter({ !$0.isWhitespace }) == stitched[i + 4].line.text.filter({ !$0.isWhitespace }),
               stitched[i + 1].line.text.contains(":"),
               !stitched[i + 2].line.text.contains("日"),
               (stitched[i + 2].line.brokenAmount || stitched[i + 2].line.confidence < 0.5),
               stitched[i + 3].center - stitched[i + 2].center < 2 * row.height {
                i += 3
                continue
            }
            result.append(row.line)
            i += 1
        }
        return result
    }

    private static func prepareTile(_ tile: CGImage, contrast: Int = 2) throws -> CGImage {
        let width = max(tile.width, min(960, tile.width * 4))
        let height = max(1, tile.height * width / tile.width)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let data = context.data else { throw LedgerError.unreadableImage }
        context.interpolationQuality = .high
        context.draw(tile, in: CGRect(x: 0, y: 0, width: width, height: height))
        // Gray timestamps and yellow credits are easily lost on white. Use the
        // darkest channel and double contrast. Leave dark-mode screenshots intact.
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        let sample = stride(from: 0, to: width * height * 4, by: 4 * 127)
        let bright = sample.reduce(0) { $0 + (pixels[$1 + 1] > 170 ? 1 : 0) }
        if bright > width * height / 254 {
            let levels = (0...255).map { UInt8(clamping: 255 - (255 - $0) * contrast) }
            var offset = 0
            while offset < width * height * 4 {
                let low = min(pixels[offset], pixels[offset + 1], pixels[offset + 2])
                let value = levels[Int(low)]
                pixels[offset] = value
                pixels[offset + 1] = value
                pixels[offset + 2] = value
                offset += 4
            }
        }
        guard let output = context.makeImage() else { throw LedgerError.unreadableImage }
        return output
    }

    private static func readText(_ image: CGImage, statement: Bool = false) throws -> [TextRow] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        if !statement {
            request.customWords = ["实付金额", "交易时间", "付款成功", "微信支付", "支付宝", "商户全称"]
        }
        try VNImageRequestHandler(cgImage: image).perform([request])
        // Tall, isolated glyphs at the far left of a statement are often payment logos.
        let observations = (request.results ?? []).filter { item in
            let box = item.boundingBox
            let height = box.height * CGFloat(image.height)
            let isLogo = box.maxX < 0.18 && height > CGFloat(image.width) * 0.06
            if statement && box.maxX <= 0.19 && height > CGFloat(image.width) * 0.05 { return false }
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
            let center = (1 - row[0].boundingBox.midY) * CGFloat(image.height)
            let text = pieces.map(\.string).joined(separator: " ")
            // Do not turn a broken decimal such as "-32 00" into "-3200".
            let brokenAmount = statement && text.range(of: #"[+−-]\d+\s+\d{2}$"#, options: .regularExpression) != nil
            let line = ReceiptLine(text: text, confidence: confidence, brokenAmount: brokenAmount)
            return TextRow(line: line, center: center, height: row[0].boundingBox.height * CGFloat(image.height),
                           margin: min(center, CGFloat(image.height) - center))
        }
    }
}
