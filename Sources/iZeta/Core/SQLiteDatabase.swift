import Foundation
import SQLite3

/// Database SQLite: struttura, righe a pagine, modifica delle celle e comandi SQL.
final class SQLiteDatabase {
    enum Value: Equatable, Hashable {
        case null, integer(Int64), real(Double), text(String), blob(Data)

        var text: String {
            switch self {
            case .null: return "NULL"
            case .integer(let i): return String(i)
            case .real(let r): return String(r)
            case .text(let s): return s
            case .blob(let d): return "BLOB, \(d.count) byte"
            }
        }

        /// Il testo scritto dall'utente nel tipo più adatto: chi digita un numero ottiene un numero.
        static func guess(_ s: String) -> Value {
            if let i = Int64(s), String(i) == s { return .integer(i) }
            if s.contains("."), let r = Double(s), r.isFinite { return .real(r) }
            return .text(s)
        }
    }

    struct Table: Identifiable, Hashable {
        let name: String
        let type: String
        let sql: String
        var id: String { type + name }
        var isView: Bool { type == "view" }
    }

    struct Column: Hashable {
        let name: String
        let type: String
        let notNull: Bool
        let primaryKey: Int
        let defaultValue: String?
    }

    struct Rows {
        var columns: [String] = []
        /// `id` è il rowid, nil quando la riga non è modificabile (viste, tabelle WITHOUT ROWID, interrogazioni).
        var rows: [(id: Int64?, values: [Value])] = []
        /// Righe modificate dall'ultimo comando.
        var changes = 0
        var truncated = false
    }

    private var db: OpaquePointer?
    let readOnly: Bool
    private let lock = NSRecursiveLock()

    init(url: URL, readOnly: Bool = false) throws {
        self.readOnly = readOnly
        let flags = (readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE) | SQLITE_OPEN_FULLMUTEX
        let r = sqlite3_open_v2(url.path, &db, flags, nil)
        guard r == SQLITE_OK else {
            let m = db.map { String(cString: sqlite3_errmsg($0)) } ?? "errore \(r)"
            sqlite3_close_v2(db)
            db = nil
            throw ArchiveError.io("Database non apribile: \(m)")
        }
        sqlite3_busy_timeout(db, 3000)
        // un file che non è un database dà errore solo alla prima lettura
        do { _ = try query("SELECT count(*) FROM sqlite_master") } catch {
            sqlite3_close_v2(db)
            db = nil
            throw ArchiveError.io("Il file non è un database SQLite leggibile (o è cifrato).")
        }
    }

    deinit { sqlite3_close_v2(db) }

    static func quote(_ name: String) -> String { "\"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }

    static func isDatabase(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        return (try? h.read(upToCount: 16)) == Data("SQLite format 3\0".utf8)
    }

    private var message: String { db.map { String(cString: sqlite3_errmsg($0)) } ?? "database chiuso" }

    // MARK: Esecuzione

    /// Esegue uno o più comandi; restituisce le righe dell'ultimo che ne produce.
    func query(_ sql: String, _ parameters: [Value] = [], limit: Int = 10_000) throws -> Rows {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { throw ArchiveError.io("Database chiuso.") }
        var result = Rows()
        let before = sqlite3_total_changes(db)
        try sql.withCString { start in
            var next: UnsafePointer<CChar>? = start
            while let current = next, current.pointee != 0 {
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, current, -1, &stmt, &next) == SQLITE_OK else { throw ArchiveError.io(message) }
                guard let stmt else { continue } // spazi o commenti
                defer { sqlite3_finalize(stmt) }
                let wanted = Int(sqlite3_bind_parameter_count(stmt))
                for (i, v) in parameters.prefix(wanted).enumerated() { try bind(v, to: Int32(i + 1), in: stmt) }
                let n = sqlite3_column_count(stmt)
                if n > 0 {
                    result.columns = (0..<n).map { sqlite3_column_name(stmt, $0).map { String(cString: $0) } ?? "" }
                    result.rows = []
                    result.truncated = false
                }
                while true {
                    let r = sqlite3_step(stmt)
                    if r == SQLITE_DONE { break }
                    guard r == SQLITE_ROW else { throw ArchiveError.io(message) }
                    if result.rows.count >= limit { result.truncated = true; break }
                    result.rows.append((nil, (0..<n).map { Self.column(stmt, $0) }))
                }
            }
        }
        result.changes = Int(sqlite3_total_changes(db) - before)
        return result
    }

    private func bind(_ v: Value, to i: Int32, in stmt: OpaquePointer) throws {
        // SQLite deve copiare i dati: il puntatore vale solo durante la chiamata
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        let r: Int32
        switch v {
        case .null: r = sqlite3_bind_null(stmt, i)
        case .integer(let n): r = sqlite3_bind_int64(stmt, i, n)
        case .real(let d): r = sqlite3_bind_double(stmt, i, d)
        case .text(let s): r = sqlite3_bind_text(stmt, i, s, Int32(s.utf8.count), transient)
        case .blob(let d):
            r = d.isEmpty ? sqlite3_bind_zeroblob(stmt, i, 0)
                : d.withUnsafeBytes { sqlite3_bind_blob(stmt, i, $0.baseAddress, Int32(d.count), transient) }
        }
        guard r == SQLITE_OK else { throw ArchiveError.io(message) }
    }

    private static func column(_ stmt: OpaquePointer, _ i: Int32) -> Value {
        switch sqlite3_column_type(stmt, i) {
        case SQLITE_INTEGER: return .integer(sqlite3_column_int64(stmt, i))
        case SQLITE_FLOAT: return .real(sqlite3_column_double(stmt, i))
        case SQLITE_TEXT:
            guard let p = sqlite3_column_text(stmt, i) else { return .text("") }
            return .text(String(decoding: UnsafeBufferPointer(start: p, count: Int(sqlite3_column_bytes(stmt, i))), as: UTF8.self))
        case SQLITE_BLOB:
            guard let p = sqlite3_column_blob(stmt, i) else { return .blob(Data()) }
            return .blob(Data(bytes: p, count: Int(sqlite3_column_bytes(stmt, i))))
        default: return .null
        }
    }

    // MARK: Struttura

    func tables() throws -> [Table] {
        try query("SELECT name, type, coalesce(sql, '') FROM sqlite_master WHERE type IN ('table','view') AND name NOT LIKE 'sqlite\\_%' ESCAPE '\\' ORDER BY type, name COLLATE NOCASE")
            .rows.map { Table(name: $0.values[0].text, type: $0.values[1].text, sql: $0.values[2].text) }
    }

    func columns(of table: String) throws -> [Column] {
        try query("PRAGMA table_info(\(Self.quote(table)))").rows.map { r in
            let pk: Int
            if case .integer(let i) = r.values[5] { pk = Int(i) } else { pk = 0 }
            return Column(name: r.values[1].text, type: r.values[2].text, notNull: r.values[3] == .integer(1), primaryKey: pk,
                          defaultValue: r.values[4] == .null ? nil : r.values[4].text)
        }
    }

    /// Nome con cui leggere il rowid (una colonna dell'utente può nascondere "rowid"); nil se la tabella non lo ha.
    private func rowidName(_ table: Table) throws -> String? {
        if table.isView { return nil }
        let names = Set(try columns(of: table.name).map { $0.name.lowercased() })
        guard let free = ["rowid", "_rowid_", "oid"].first(where: { !names.contains($0) }) else { return nil }
        return (try? query("SELECT \(free) FROM \(Self.quote(table.name)) LIMIT 0")) == nil ? nil : free
    }

    private func condition(_ table: Table, filter: String) throws -> (String, [Value]) {
        guard !filter.isEmpty else { return ("", []) }
        let cols = try columns(of: table.name)
        let escaped = filter.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
        let clause = cols.map { "CAST(\(Self.quote($0.name)) AS TEXT) LIKE ?1 ESCAPE '\\'" }.joined(separator: " OR ")
        return (" WHERE " + clause, [.text("%\(escaped)%")])
    }

    func count(_ table: Table, filter: String = "") throws -> Int {
        let (w, p) = try condition(table, filter: filter)
        if case .integer(let n)? = try query("SELECT count(*) FROM \(Self.quote(table.name))\(w)", p).rows.first?.values.first { return Int(n) }
        return 0
    }

    func rows(_ table: Table, filter: String = "", orderBy: String? = nil, ascending: Bool = true, offset: Int, limit: Int) throws -> Rows {
        let rowid = try rowidName(table)
        let (w, p) = try condition(table, filter: filter)
        var sql = "SELECT \(rowid.map { "\($0), " } ?? "")* FROM \(Self.quote(table.name))\(w)"
        if let orderBy { sql += " ORDER BY \(Self.quote(orderBy)) \(ascending ? "ASC" : "DESC")" }
        sql += " LIMIT \(limit) OFFSET \(offset)"
        var r = try query(sql, p)
        if rowid != nil {
            r.columns.removeFirst()
            r.rows = r.rows.map { row in
                if case .integer(let id) = row.values[0] { return (id, Array(row.values.dropFirst())) }
                return (nil, Array(row.values.dropFirst()))
            }
        }
        return r
    }

    // MARK: Modifica

    func update(_ table: Table, row: Int64, column: String, to value: Value) throws {
        guard let rowid = try rowidName(table) else { throw ArchiveError.io("Questa tabella non è modificabile riga per riga.") }
        let r = try query("UPDATE \(Self.quote(table.name)) SET \(Self.quote(column)) = ? WHERE \(rowid) = ?", [value, .integer(row)])
        guard r.changes > 0 else { throw ArchiveError.io("La riga non esiste più.") }
    }

    func insert(_ table: Table, values: [(String, Value)]) throws {
        let sql = values.isEmpty ? "INSERT INTO \(Self.quote(table.name)) DEFAULT VALUES"
            : "INSERT INTO \(Self.quote(table.name)) (\(values.map { Self.quote($0.0) }.joined(separator: ", "))) VALUES (\(values.map { _ in "?" }.joined(separator: ", ")))"
        _ = try query(sql, values.map(\.1))
    }

    func delete(_ table: Table, rows: [Int64]) throws {
        guard let rowid = try rowidName(table) else { throw ArchiveError.io("Questa tabella non è modificabile riga per riga.") }
        for id in rows { _ = try query("DELETE FROM \(Self.quote(table.name)) WHERE \(rowid) = ?", [.integer(id)]) }
    }

    func dropTable(_ table: Table) throws {
        _ = try query("DROP \(table.isView ? "VIEW" : "TABLE") \(Self.quote(table.name))")
    }

    /// Righe in formato CSV (RFC 4180).
    static func csv(_ rows: Rows) -> String {
        func cell(_ s: String) -> String {
            s.contains { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" || $0 == "\r\n" } ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
        }
        func value(_ v: Value) -> String {
            switch v {
            case .null: return ""
            case .blob(let d): return d.base64EncodedString()
            default: return cell(v.text)
            }
        }
        return ([rows.columns.map(cell)] + rows.rows.map { $0.values.map(value) }).map { $0.joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }
}
