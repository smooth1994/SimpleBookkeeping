import CryptoKit
import Foundation

struct CSVFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct CSVImport {
    let entries: [LedgerEntry]
    let skipped: Int
    let weChat: WeChatSummary?

    func save(to store: LedgerStore) async throws -> [LedgerEntry] {
        try await store.saveBatch(entries, skipExistingIDs: true)
    }
}

enum LedgerCSV {
    private static let columns = ["日期", "收支", "金额", "分类", "商家", "备注", "记录ID", "图片摘要", "创建时间戳", "交易时间戳"]
    private static let aliases = ["时间": "日期", "交易时间": "日期", "日期时间": "日期", "类型": "收支",
                                  "方向": "收支", "收支类型": "收支", "金额(元)": "金额", "金额（元）": "金额",
                                  "商家/对方": "商家", "商户": "商家", "交易对方": "商家"]

    private static func dateFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = .ledger
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }

    // Keep potentially active spreadsheet cells as text. Escape leading quotes reversibly.
    private static func protected(_ text: String) -> String {
        let trimmed = text.drop(while: \.isWhitespace)
        if text.hasPrefix("'") || trimmed.first.map({ "=+-@".contains($0) }) == true { return "'" + text }
        return text
    }

    private static func quoted(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    static func encode(_ entries: [LedgerEntry]) -> Data {
        let formatter = dateFormatter()
        var csv = "\u{FEFF}" + columns.joined(separator: ",") + "\r\n"
        for entry in entries {
            let fields = [formatter.string(from: entry.date), entry.direction.rawValue,
                          Money.string(entry.cents, grouped: false), entry.category.rawValue,
                          protected(entry.merchant), protected(entry.note), entry.id.uuidString,
                          protected(entry.fingerprint ?? ""), String(entry.createdAt.timeIntervalSince1970),
                          String(entry.date.timeIntervalSince1970)]
            csv += fields.map(quoted).joined(separator: ",") + "\r\n"
        }
        return Data(csv.utf8)
    }

    /// A quoted field may span physical lines. Track its starting line for validation errors.
    private static func readRows(_ data: Data, consume: (Int, [String]) throws -> Void) throws {
        guard var text = String(data: data, encoding: .utf8), !data.contains(0) else {
            throw CSVFailure("请将 CSV 文件保存为 UTF-8 编码后重试。")
        }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        var fields: [String] = []
        var field = ""
        var inQuotes = false, afterQuote = false
        var line = 1, start = 1
        func finishField() {
            fields.append(field)
            field = ""
            afterQuote = false
        }
        func finishRow() throws {
            finishField()
            if fields.count > 1 || !fields[0].allSatisfy(\.isWhitespace) { try consume(start, fields) }
            fields.removeAll(keepingCapacity: true)
            start = line + 1
        }
        for char in text {
            let newline = char == "\n" || char == "\r\n" || char == "\r"
            if inQuotes {
                if char == "\"" { inQuotes = false; afterQuote = true }
                else { field.append(char) }
            } else if char == "," {
                finishField()
            } else if newline {
                try finishRow()
            } else if char == "\"" && (afterQuote || field.isEmpty) {
                if afterQuote { field.append("\"") }
                afterQuote = false
                inQuotes = true
            } else if afterQuote || char == "\"" {
                throw CSVFailure("第 \(line) 行的引号格式不正确。")
            } else {
                field.append(char)
            }
            if newline { line += 1 }
        }
        guard !inQuotes else { throw CSVFailure("第 \(start) 行有未闭合的引号。") }
        try finishRow()
    }

    static func decode(_ data: Data) throws -> [LedgerEntry] {
        let formatter = dateFormatter()
        var indices: [String: Int] = [:]
        var width = 0
        var entries: [LedgerEntry] = []
        try readRows(data) { line, fields in
            if width == 0 {
                width = fields.count
                for (index, field) in fields.enumerated() {
                    let title = field.trimmingCharacters(in: .whitespacesAndNewlines)
                    let key = aliases[title] ?? title
                    guard columns.contains(key) else { continue }
                    guard indices[key] == nil else { throw CSVFailure("表头中的「\(key)」重复。") }
                    indices[key] = index
                }
                guard ["日期", "收支", "金额"].allSatisfy({ indices[$0] != nil }) else {
                    throw CSVFailure("CSV 首行需包含「日期、收支、金额」三列。可先导出账本作为模板。")
                }
                return
            }
            func invalid(_ message: String) -> CSVFailure { CSVFailure("第 \(line) 行\(message)") }
            guard fields.count == width else { throw invalid("的列数与表头不一致。") }
            func value(_ key: String) -> String {
                indices[key].map { fields[$0].trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            }
            func raw(_ key: String) -> String {
                guard let index = indices[key] else { return "" }
                let text = fields[index]
                if indices["记录ID"] != nil, text.first == "'" {
                    let original = String(text.dropFirst())
                    if protected(original) == text { return original }
                }
                return text
            }
            var dateText = value("日期").replacingOccurrences(of: "/", with: "-")
            if dateText.count == 10 { dateText += " 00:00:00" }
            if dateText.count == 16 { dateText += ":00" }
            guard let date = formatter.date(from: dateText), formatter.string(from: date) == dateText else {
                throw invalid("日期无效，请使用 2026-12-23 19:25:00 或 2026-12-23。")
            }
            guard let direction = Direction(rawValue: value("收支")) else { throw invalid("收支应为「收入」或「支出」。") }
            guard let cents = Money.cents(value("金额")) else { throw invalid("金额应为正数，最多两位小数。") }
            var entry = LedgerEntry(direction: direction, cents: cents, merchant: raw("商家"), date: date, note: raw("备注"))
            if value("分类").isEmpty { entry.category = entry.suggestedCategory }
            else if let category = Category(rawValue: value("分类")) { entry.category = category }
            else { throw invalid("分类不受支持，请改为应用内的分类或留空。") }
            if !value("记录ID").isEmpty {
                guard let id = UUID(uuidString: value("记录ID")) else { throw invalid("记录 ID 无效。") }
                entry.id = id
            }
            if !raw("图片摘要").isEmpty { entry.fingerprint = raw("图片摘要") }
            for key in ["创建时间戳", "交易时间戳"] where !value(key).isEmpty {
                guard let number = Double(value(key)), number.isFinite, (-62135596800..<253402300800).contains(number) else {
                    throw invalid("的\(key)无效。")
                }
                let precise = Date(timeIntervalSince1970: number)
                if key == "创建时间戳" { entry.createdAt = precise }
                else if formatter.string(from: precise) == dateText { entry.date = precise }
            }
            if value("记录ID").isEmpty && entry.fingerprint == nil {
                // Imported rows without a stable ID need a key that survives another import.
                let identity = [dateText, direction.rawValue, String(cents), entry.merchant, entry.note]
                let digest = SHA256.hash(data: try JSONEncoder().encode(identity))
                entry.fingerprint = "csv:" + digest.map { String(format: "%02x", $0) }.joined()
            }
            entries.append(entry)
        }
        guard !entries.isEmpty else { throw CSVFailure("文件中没有账单，请在表头下方添加数据。") }
        return entries
    }

    static func preview(_ data: Data, store: LedgerStore) async throws -> CSVImport {
        try await preview(decode(data), store: store)
    }

    private static func preview(_ decoded: [LedgerEntry], weChat: WeChatSummary? = nil,
                                store: LedgerStore) async throws -> CSVImport {
        let saved = try await store.search(LedgerQuery())
        var ids = Set(saved.map(\.id))
        var keys = Set(saved.compactMap(\.fingerprint))
        let entries = decoded.filter { entry in
            guard !ids.contains(entry.id) else { return false }
            if let key = entry.fingerprint, !keys.insert(key).inserted { return false }
            ids.insert(entry.id)
            return true
        }
        return CSVImport(entries: entries, skipped: decoded.count - entries.count, weChat: weChat)
    }

    static func read(_ url: URL, store: LedgerStore) async throws -> CSVImport {
        let ext = url.pathExtension.lowercased()
        guard ["csv", "xlsx"].contains(ext) else { throw CSVFailure("请选择 CSV 文件或微信支付账单（.xlsx）。") }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        if ext == "xlsx" {
            let statement = try WeChatStatement.decode(url)
            return try await preview(statement.entries, weChat: statement.summary, store: store)
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return try await preview(data, store: store)
    }

    static func export(store: LedgerStore) async throws -> URL {
        let entries = try await store.search(LedgerQuery())
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stamp = dateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let url = directory.appendingPathComponent("简记账-\(stamp).csv")
        do {
            try encode(entries).write(to: url, options: [.atomic, .completeFileProtection])
            return url
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }
}
