import Foundation
import WCDBSwift

enum LedgerError: LocalizedError {
    case storage, invalidAmount, entryMissing, unreadableImage, recognitionFailed

    var errorDescription: String? {
        switch self {
        case .storage: return "无法读写本地账本，请检查可用空间后重试。"
        case .invalidAmount: return "请填写大于零的金额，最多保留两位小数。"
        case .entryMissing: return "这条记录已不存在，请返回账单刷新。"
        case .unreadableImage: return "图片读取失败，请换一张清晰的账单截图。"
        case .recognitionFailed: return "设备未能完成文字识别，请重试或手动记账。"
        }
    }
}

enum SaveResult {
    case saved(LedgerEntry)
    case duplicate(LedgerEntry)
    case similar
}

/// WCDB model, deliberately separate from the editable draft. Only the image digest is persisted.
private struct LedgerRow: TableCodable {
    var id: String
    var fingerprint: String?
    var cents: Int64
    var merchant: String
    var direction: String
    var category: String
    var note: String
    var timestamp: Date
    var createdAt: Date

    enum CodingKeys: String, CodingTableKey {
        typealias Root = LedgerRow
        case id, fingerprint, cents, merchant, direction, category, note, timestamp, createdAt
        static let objectRelationalMapping = TableBinding(CodingKeys.self) {
            BindColumnConstraint(.id, isPrimary: true)
            BindColumnConstraint(.fingerprint, isUnique: true)
            BindIndex(timestamp, namedWith: "_byDate")
        }
    }

    init(_ entry: LedgerEntry) {
        id = entry.id.uuidString
        fingerprint = entry.fingerprint
        cents = entry.cents
        merchant = entry.merchant
        direction = entry.direction.rawValue
        category = entry.category.rawValue
        note = entry.note
        timestamp = entry.date
        createdAt = entry.createdAt
    }

    func entry() throws -> LedgerEntry {
        guard let uuid = UUID(uuidString: id), let kind = Direction(rawValue: direction),
              let group = Category(rawValue: category) else { throw LedgerError.storage }
        return LedgerEntry(id: uuid, direction: kind, cents: cents, merchant: merchant, category: group,
                           date: timestamp, note: note, fingerprint: fingerprint, createdAt: createdAt)
    }
}

struct LedgerQuery: Equatable {
    var text = ""
    var month: Date?
    var year: Date?
    var direction: Direction?
    var category: Category?
}

actor LedgerStore {
    static let shared = LedgerStore()
    private static let table = "ledger_entries"
    private typealias Key = LedgerRow.CodingKeys
    private let file: URL?
    private var database: Database?
    private var hasBudgetTable = false

    init(file: URL? = nil) {
        self.file = file
    }

    static func localFile(in manager: FileManager = .default) throws -> URL {
        let directory = try manager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                        appropriateFor: nil, create: true)
        return directory.appendingPathComponent("ledger.db")
    }

    private func connect() throws -> Database {
        if let database { return database }
        let file = try self.file ?? Self.localFile()
        let db = Database(at: file)
        try db.create(table: Self.table, of: LedgerRow.self)
        database = db
        return db
    }

    func entries(in month: Date) throws -> [LedgerEntry] {
        try search(LedgerQuery(month: month))
    }

    func annualReport(for date: Date) throws -> AnnualReport {
        try Task.checkCancellation()
        guard let range = Calendar.ledger.dateInterval(of: .year, for: date) else { throw LedgerError.storage }
        // Group in WCDB so the summary never loads a year's worth of individual receipts.
        let statement = StatementSelect()
            .select(Key.direction, Key.category, Key.cents.sum(), Key.id.count())
            .from(Self.table)
            .where(Key.timestamp >= range.start && Key.timestamp < range.end)
            .group(by: Key.direction, Key.category)
            .order(by: Key.cents.sum().asOrder().order(.descending), Key.category.asOrder().order(.ascending))
        var groups: [Direction: [AnnualReport.Group]] = [:]
        for row in try connect().getRows(from: statement) {
            guard let direction = Direction(rawValue: row[0].stringValue),
                  let category = Category(rawValue: row[1].stringValue) else { throw LedgerError.storage }
            groups[direction, default: []].append(.init(category: category, cents: row[2].int64Value,
                                                        count: row[3].intValue))
        }
        return AnnualReport(groups: groups)
    }

    func search(_ query: LedgerQuery) throws -> [LedgerEntry] {
        try Task.checkCancellation()
        var conditions: [WCDBSwift.Expression] = []
        if let month = query.month {
            guard let range = Calendar.ledger.dateInterval(of: .month, for: month) else { throw LedgerError.storage }
            conditions.append(Key.timestamp >= range.start && Key.timestamp < range.end)
        }
        if let year = query.year {
            guard let range = Calendar.ledger.dateInterval(of: .year, for: year) else { throw LedgerError.storage }
            conditions.append(Key.timestamp >= range.start && Key.timestamp < range.end)
        }
        if let direction = query.direction { conditions.append(Key.direction == direction.rawValue) }
        if let category = query.category { conditions.append(Key.category == category.rawValue) }

        // AND across terms, OR across text fields. Match amounts exactly in fen.
        let terms = query.text.split(whereSeparator: \.isWhitespace)
        for term in Set(terms) {
            let word = String(term)
            let number = word.folding(options: .widthInsensitive, locale: Locale(identifier: "zh_CN"))
                .trimmingCharacters(in: CharacterSet(charactersIn: "¥￥元"))
            if let cents = Money.cents(number) {
                conditions.append(Key.cents == cents)
                continue
            }
            let literal = word.replacingOccurrences(of: "!", with: "!!")
                .replacingOccurrences(of: "%", with: "!%")
                .replacingOccurrences(of: "_", with: "!_")
            let pattern = "%" + literal + "%"
            conditions.append(Key.merchant.like(pattern).escape("!") ||
                              Key.note.like(pattern).escape("!") ||
                              Key.category.like(pattern).escape("!"))
        }
        let condition = conditions.first.map { first in
            conditions.dropFirst().reduce(first) { $0 && $1 }
        }
        let rows: [LedgerRow] = try connect().getObjects(fromTable: Self.table, where: condition,
            orderBy: [Key.timestamp.asOrder().order(.descending), Key.createdAt.asOrder().order(.descending),
                      Key.id.asOrder().order(.ascending)])
        try Task.checkCancellation()
        return try rows.map { try $0.entry() }
    }

    func categoryShortcuts(for direction: Direction) throws -> [Category] {
        let values = try connect().getColumn(on: Key.category, fromTable: Self.table,
            where: Key.direction == direction.rawValue,
            orderBy: [Key.timestamp.asOrder().order(.descending), Key.createdAt.asOrder().order(.descending),
                      Key.id.asOrder().order(.ascending)], limit: 60)
        return Category.shortcuts(for: direction, recent: values.compactMap { Category(rawValue: $0.stringValue) })
    }

    func existing(fingerprint: String) throws -> LedgerEntry? {
        let row: LedgerRow? = try connect().getObject(fromTable: Self.table, where: Key.fingerprint == fingerprint)
        return try row?.entry()
    }

    private static func hasSimilar(_ row: LedgerRow, in db: SelectInterface & HandleRepresentable) throws -> Bool {
        guard let day = Calendar.ledger.dateInterval(of: .day, for: row.timestamp) else { return false }
        let rows: [LedgerRow] = try db.getObjects(fromTable: table,
            where: Key.cents == row.cents && Key.timestamp >= day.start && Key.timestamp < day.end)
        return rows.contains { $0.direction == row.direction &&
            ($0.merchant == row.merchant || $0.merchant.isEmpty || row.merchant.isEmpty) }
    }

    func reviewBatch(_ drafts: [ReceiptDraft], imageKey: String) throws -> [BatchItem] {
        let db = try connect()
        return try drafts.enumerated().map { index, draft in
            // Keep the source row stable across edits and partial imports, even for identical fares.
            let key = drafts.count == 1 ? imageKey : "\(imageKey):\(index)"
            if let saved = try existing(fingerprint: key) {
                return BatchItem(entry: saved, reason: "已入账", recorded: true, selected: false)
            }
            var entry = draft.entry
            entry.fingerprint = key
            let similar = try Self.hasSimilar(LedgerRow(entry), in: db)
            let reason = similar ? "当天有相似记录" : draft.reviewReason
            return BatchItem(entry: entry, reason: reason, recorded: false, selected: reason == nil)
        }
    }

    func categorySuggestions(for entries: [LedgerEntry]) -> [LedgerEntry] {
        var suggestions: [LedgerEntry] = []
        for entry in entries where entry.category == .other {
            if Task.isCancelled { return [] }
            var suggestion = entry
            suggestion.category = entry.suggestedCategory
            if suggestion.category != .other { suggestions.append(suggestion) }
        }
        return suggestions
    }

    /// Apply only reviewed suggestions. Do not overwrite a concurrent edit or insert a missing row.
    func applyCategorySuggestions(_ suggestions: [LedgerEntry]) throws -> Int {
        let table = Self.table
        var updated = 0
        try connect().run(transaction: { handle in
            for entry in suggestions where entry.category != .other {
                let row = LedgerRow(entry)
                // Compare the persisted dates in Swift. Rendering fractional seconds as
                // SQL literals can round them and skip a record that has not changed.
                var original = entry
                original.category = .other
                guard let current: LedgerRow = try handle.getObject(fromTable: table, where: Key.id == row.id),
                      try current.entry() == original else { continue }
                try handle.update(table: table, on: Key.category, with: row, where: Key.id == row.id)
                updated += Int(handle.changes)
            }
        })
        return updated
    }

    func saveBatch(_ entries: [LedgerEntry], skipExistingIDs: Bool = false) throws -> [LedgerEntry] {
        guard entries.allSatisfy({ $0.cents > 0 }) else { throw LedgerError.invalidAmount }
        var saved: [LedgerEntry] = []
        let table = Self.table
        try connect().run(transaction: { handle in
            for entry in entries {
                // CSV backups preserve IDs. Recheck inside the transaction after preview.
                if skipExistingIDs,
                   let _: LedgerRow = try handle.getObject(fromTable: table, where: Key.id == entry.id.uuidString) {
                    continue
                }
                if let key = entry.fingerprint,
                   let _: LedgerRow = try handle.getObject(fromTable: table, where: Key.fingerprint == key) {
                    continue
                }
                try handle.insert(LedgerRow(entry), intoTable: table)
                saved.append(entry)
            }
        })
        return saved
    }

    func save(_ entry: LedgerEntry, editing: Bool = false, automatic: Bool = false) throws -> SaveResult {
        guard entry.cents > 0 else { throw LedgerError.invalidAmount }
        let row = LedgerRow(entry)
        let table = Self.table
        var result = SaveResult.saved(entry)
        // A second process may import the same screenshot. Check and insert in one WCDB transaction.
        try connect().run(transaction: { handle in
            if let key = entry.fingerprint,
               let other: LedgerRow = try handle.getObject(fromTable: table, where: Key.fingerprint == key),
               other.id != row.id {
                result = .duplicate(try other.entry())
                return
            }
            if automatic, try Self.hasSimilar(row, in: handle) {
                result = .similar
                return
            }
            if editing {
                try handle.update(table: table, on: Key.all, with: row, where: Key.id == row.id)
                guard handle.changes == 1 else { throw LedgerError.entryMissing }
            } else {
                try handle.insert(row, intoTable: table)
            }
        })
        return result
    }

    func delete(_ id: UUID) throws {
        try connect().delete(fromTable: Self.table, where: Key.id == id.uuidString)
    }
}

/// Each plan is one atomic row. Its key is a local calendar month, not an instant.
struct MonthlyBudget: Equatable {
    let total: Int64
    let limits: [Category: Int64]

    init?(total: Int64, limits: [Category: Int64] = [:]) {
        guard (1...99_999_999_999).contains(total),
              limits.values.allSatisfy({ (1...total).contains($0) }),
              limits.values.reduce(0, +) <= total else { return nil }
        self.total = total
        self.limits = limits
    }
}

private struct BudgetRow: TableCodable {
    let month: Int
    let total: Int64
    let limits: Data

    enum CodingKeys: String, CodingTableKey {
        typealias Root = BudgetRow
        case month, total, limits
        static let objectRelationalMapping = TableBinding(CodingKeys.self) {
            BindColumnConstraint(.month, isPrimary: true)
        }
    }

    static func key(_ date: Date) -> Int {
        let calendar = Calendar.ledger
        return calendar.component(.year, from: date) * 100 + calendar.component(.month, from: date)
    }
}

extension LedgerStore {
    private static let budgets = "monthly_budgets"

    private func budgetDatabase() throws -> Database {
        let db = try connect()
        if !hasBudgetTable {
            try db.create(table: Self.budgets, of: BudgetRow.self)
            hasBudgetTable = true
        }
        return db
    }

    func budget(for date: Date) throws -> MonthlyBudget? {
        guard let row: BudgetRow = try budgetDatabase().getObject(fromTable: Self.budgets,
            where: BudgetRow.CodingKeys.month == BudgetRow.key(date)) else { return nil }
        let limits = try JSONDecoder().decode([Category: Int64].self, from: row.limits)
        guard let plan = MonthlyBudget(total: row.total, limits: limits) else { throw LedgerError.storage }
        return plan
    }

    func setBudget(_ plan: MonthlyBudget?, for date: Date) throws {
        let key = BudgetRow.key(date)
        if let plan {
            let row = BudgetRow(month: key, total: plan.total, limits: try JSONEncoder().encode(plan.limits))
            try budgetDatabase().insertOrReplace(row, intoTable: Self.budgets)
        } else {
            try budgetDatabase().delete(fromTable: Self.budgets, where: BudgetRow.CodingKeys.month == key)
        }
    }
}
