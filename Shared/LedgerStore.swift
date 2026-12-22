import Foundation
import WCDBSwift

enum LedgerError: LocalizedError {
    case groupUnavailable, storage, invalidAmount, entryMissing, unreadableImage, recognitionFailed

    var errorDescription: String? {
        switch self {
        case .groupUnavailable: return "无法打开共享账本。请检查主应用和分享扩展的 App Group 配置。"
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

actor LedgerStore {
    static let shared = LedgerStore()
    private static let table = "ledger_entries"
    private typealias Key = LedgerRow.CodingKeys
    private let file: URL?
    private var database: Database?

    init(file: URL? = nil) {
        if let file {
            self.file = file
        } else if let group = Bundle.main.object(forInfoDictionaryKey: "LedgerAppGroup") as? String {
            self.file = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
                .appendingPathComponent("ledger.db")
        } else {
            self.file = nil
        }
    }

    private func connect() throws -> Database {
        if let database { return database }
        guard let file else { throw LedgerError.groupUnavailable }
        let db = Database(at: file)
        try db.create(table: Self.table, of: LedgerRow.self)
        database = db
        return db
    }

    func entries(in month: Date) throws -> [LedgerEntry] {
        guard let range = Calendar.ledger.dateInterval(of: .month, for: month) else { throw LedgerError.storage }
        let rows: [LedgerRow] = try connect().getObjects(fromTable: Self.table,
            where: Key.timestamp >= range.start && Key.timestamp < range.end,
            orderBy: [Key.timestamp.asOrder().order(.descending), Key.createdAt.asOrder().order(.descending)])
        return try rows.map { try $0.entry() }
    }

    func existing(fingerprint: String) throws -> LedgerEntry? {
        let row: LedgerRow? = try connect().getObject(fromTable: Self.table, where: Key.fingerprint == fingerprint)
        return try row?.entry()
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
            if automatic, let day = Calendar.ledger.dateInterval(of: .day, for: entry.date) {
                let rows: [LedgerRow] = try handle.getObjects(fromTable: table,
                    where: Key.cents == entry.cents && Key.timestamp >= day.start && Key.timestamp < day.end)
                if rows.contains(where: { $0.direction == row.direction &&
                    ($0.merchant == row.merchant || $0.merchant.isEmpty || row.merchant.isEmpty) }) {
                    result = .similar
                    return
                }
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
