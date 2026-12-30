import Foundation
import SQLite3

struct DiaryError: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct Archive: Codable {
    var format = 1
    var computers: [String: String]
    var records: [Frame]
}

// Owned by the recorder's serial queue. No UI thread ever opens a second writer.
final class DiaryStore {
    private var db: OpaquePointer?
    private var currentHour: Date?
    let url: URL
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    static var defaultFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(
            "MacDiary", isDirectory: true)
    }
    init(folder: URL, create: Bool = true) throws {
        let fm = FileManager.default
        if create {
            try fm.createDirectory(
                at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        url = folder.appendingPathComponent("MacDiary.sqlite")
        let flags = SQLITE_OPEN_READWRITE | (create ? SQLITE_OPEN_CREATE : 0)
        guard sqlite3_open_v2(url.path, &db, flags, nil) == SQLITE_OK else {
            let problem = error
            sqlite3_close(db)
            db = nil
            throw problem
        }
        sqlite3_busy_timeout(db, 3000)
        try execute(
            """
            PRAGMA journal_mode=WAL;
            PRAGMA synchronous=NORMAL;
            PRAGMA secure_delete=ON;
            CREATE TABLE IF NOT EXISTS records (
              machine TEXT NOT NULL, id TEXT NOT NULL, time REAL NOT NULL, kind TEXT NOT NULL,
              payload BLOB NOT NULL, PRIMARY KEY(machine,id)
            ) WITHOUT ROWID;
            CREATE INDEX IF NOT EXISTS by_time ON records(time);
            CREATE INDEX IF NOT EXISTS by_machine ON records(machine,time);
            CREATE TABLE IF NOT EXISTS hourly (
              machine TEXT NOT NULL, time REAL NOT NULL, payload BLOB NOT NULL,
              PRIMARY KEY(machine,time)
            ) WITHOUT ROWID;
            CREATE TRIGGER IF NOT EXISTS live_removed AFTER DELETE ON records WHEN OLD.kind='live'
            BEGIN
              DELETE FROM hourly WHERE machine=OLD.machine AND time<=OLD.time AND time>OLD.time-3600;
            END;
            CREATE TRIGGER IF NOT EXISTS live_added AFTER INSERT ON records WHEN NEW.kind='live'
            BEGIN
              DELETE FROM hourly WHERE machine=NEW.machine AND time<=NEW.time AND time>NEW.time-3600;
            END;
            CREATE TABLE IF NOT EXISTS computers (id TEXT PRIMARY KEY, name TEXT NOT NULL);
            """)
    }
    deinit { sqlite3_close_v2(db) }
    private var error: DiaryError { DiaryError(String(cString: sqlite3_errmsg(db))) }
    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw error }
    }
    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw error }
        return statement
    }
    private func bind(_ stmt: OpaquePointer, _ index: Int32, _ text: String) {
        sqlite3_bind_text(stmt, index, text, -1, Self.transient)
    }
    private func transaction<T>(_ operation: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try operation()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }
    func register(_ machine: String, name: String) throws {
        let stmt = try prepare("INSERT OR IGNORE INTO computers VALUES(?,?)")
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, machine)
        bind(stmt, 2, name)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw error }
    }
    func computers() throws -> [String: String] {
        let stmt = try prepare("SELECT id,name FROM computers ORDER BY name")
        defer { sqlite3_finalize(stmt) }
        var result: [String: String] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            result[String(cString: sqlite3_column_text(stmt, 0))] = String(cString: sqlite3_column_text(stmt, 1))
        }
        return result
    }
    @discardableResult func save(_ rows: [Frame]) throws -> Int {
        if rows.isEmpty { return 0 }
        return try transaction { try insert(rows) }
    }
    private func insert(_ rows: [Frame]) throws -> Int {
        let stmt = try prepare("INSERT OR IGNORE INTO records VALUES(?,?,?,?,?)")
        defer { sqlite3_finalize(stmt) }
        let encoder = JSONEncoder()
        var inserted = 0
        for row in rows {
            let bytes = try (encoder.encode(row) as NSData).compressed(using: .lzfse)
            sqlite3_reset(stmt)
            bind(stmt, 1, row.machine)
            bind(stmt, 2, row.id)
            sqlite3_bind_double(stmt, 3, row.date.timeIntervalSince1970)
            bind(stmt, 4, row.origin.rawValue)
            sqlite3_bind_blob(stmt, 5, bytes.bytes, Int32(bytes.length), Self.transient)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw error }
            inserted += Int(sqlite3_changes(db))
        }
        return inserted
    }
    private func query(_ sql: String, _ range: DateInterval, _ machine: String?) throws -> OpaquePointer {
        let stmt = try prepare(sql)
        sqlite3_bind_double(stmt, 1, range.start.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 2, range.end.timeIntervalSince1970)
        if let machine { bind(stmt, 3, machine) }
        return stmt
    }
    private func decode(_ stmt: OpaquePointer, column: Int32 = 0) throws -> Frame {
        guard let blob = sqlite3_column_blob(stmt, column) else { throw error }
        let bytes = NSData(
            bytesNoCopy: UnsafeMutableRawPointer(mutating: blob), length: Int(sqlite3_column_bytes(stmt, column)),
            freeWhenDone: false)
        return try JSONDecoder().decode(Frame.self, from: bytes.decompressed(using: .lzfse) as Data)
    }

    // Cache just-completed hours for charts. The original minute records stay
    // available for replay and exports. Triggers evict a stale cache on edits.
    func cacheCompletedHour(at now: Date, machine: String) throws {
        guard let hour = Calendar.current.dateInterval(of: .hour, for: now)?.start, hour != currentHour else { return }
        let first = currentHour ?? hour.addingTimeInterval(-3600)
        currentHour = hour
        guard first < hour else { return }
        let interval = DateInterval(start: first, duration: 3600)
        let frames = try load(interval, machine: machine).filter { $0.origin == .live }
        guard !frames.isEmpty else { return }
        var frame = Frame.total(frames)
        frame.date = first
        frame.origin = .hour
        frame.machine = machine
        let bytes = try (JSONEncoder().encode(frame) as NSData).compressed(using: .lzfse)
        let stmt = try prepare("INSERT OR REPLACE INTO hourly VALUES(?,?,?)")
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, machine)
        sqlite3_bind_double(stmt, 2, first.timeIntervalSince1970)
        sqlite3_bind_blob(stmt, 3, bytes.bytes, Int32(bytes.length), Self.transient)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw error }
    }

    func visit(_ range: DateInterval, machine: String?, useHours: Bool = false, _ receive: (Frame) throws -> Void)
        throws
    {
        let condition = "time>=?1 AND time<?2" + (machine == nil ? "" : " AND machine=?3")
        var sql = "SELECT payload, time FROM records r WHERE " + condition
        if useHours {
            sql += """
                 AND (kind!='live' OR NOT EXISTS (
                     SELECT 1 FROM hourly h WHERE h.machine=r.machine AND h.time<=r.time AND h.time>r.time-3600
                       AND h.time>=?1 AND h.time+3600<=?2
                 ))
                 UNION ALL SELECT payload,time FROM hourly WHERE \(condition) AND time+3600<=?2
                """
        }
        let stmt = try query(sql + " ORDER BY time", range, machine)
        defer { sqlite3_finalize(stmt) }
        while true {
            let result = sqlite3_step(stmt)
            if result == SQLITE_DONE { break }
            guard result == SQLITE_ROW else { throw error }
            try autoreleasepool { try receive(decode(stmt)) }
        }
    }

    func load(_ range: DateInterval, machine: String? = nil, compact: Bool = false, useHours: Bool = false) throws
        -> [Frame]
    {
        var rows = [Frame]()
        var daily = [Date: Frame]()
        let calendar = Calendar.current
        try visit(range, machine: machine, useHours: useHours) { row in
            if compact, row.event == nil {
                let day = calendar.startOfDay(for: row.date)
                daily[day, default: Frame(machine: "", date: day)].merge(row)
            } else {
                rows.append(row)
            }
        }
        if compact {
            rows.append(contentsOf: daily.values)
            rows.sort { $0.date < $1.date }
        }
        return rows
    }

    // Do not read every process snapshot into memory when dragging through years.
    func timeline(_ range: DateInterval, machine: String?) throws -> [Frame] {
        let stmt = try query(
            "SELECT machine,id,time,kind FROM records WHERE time>=? AND time<?"
                + (machine == nil ? "" : " AND machine=?") + " ORDER BY time", range, machine)
        defer { sqlite3_finalize(stmt) }
        var result = [Frame]()
        while sqlite3_step(stmt) == SQLITE_ROW {
            let machine = String(cString: sqlite3_column_text(stmt, 0))
            let id = String(cString: sqlite3_column_text(stmt, 1))
            let date = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2))
            guard let kind = Frame.Origin(rawValue: String(cString: sqlite3_column_text(stmt, 3))) else { continue }
            if kind != .event { result.append(Frame(id: id, machine: machine, date: date, origin: kind)) }
        }
        return result
    }
    func entry(_ key: Frame) throws -> Frame {
        let stmt = try prepare("SELECT payload FROM records WHERE machine=? AND id=?")
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, key.machine)
        bind(stmt, 2, key.id)
        guard sqlite3_step(stmt) == SQLITE_ROW else { throw DiaryError("该记录已更新，请刷新时间线。") }
        return try decode(stmt)
    }
    func related(to key: Frame) throws -> [Frame] {
        let interval = Calendar.current.dateInterval(of: .hour, for: key.date)!
        let start = min(interval.start, key.date.addingTimeInterval(-900))
        let range = DateInterval(start: start, end: key.date.addingTimeInterval(901))
        let stmt = try query(
            "SELECT payload FROM records WHERE time>=? AND time<? AND machine=? AND kind IN ('event','powerLog') ORDER BY time DESC",
            range, key.machine)
        defer { sqlite3_finalize(stmt) }
        var rows = [Frame]()
        while sqlite3_step(stmt) == SQLITE_ROW { rows.append(try decode(stmt)) }
        return rows
    }
    func firstLive(_ machine: String) throws -> Date? {
        let stmt = try prepare(
            "SELECT time FROM records WHERE machine=? AND kind IN ('live','hour') ORDER BY time LIMIT 1")
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, machine)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0))
    }
    @discardableResult func remove(_ range: DateInterval, machine: String?) throws -> Int {
        let sql = "DELETE FROM records WHERE time>=? AND time<?" + (machine == nil ? "" : " AND machine=?")
        let stmt = try query(sql, range, machine)
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw error }
        let count = Int(sqlite3_changes(db))
        try execute("PRAGMA wal_checkpoint(TRUNCATE)")
        return count
    }
    // Keep event timestamps and imported source boundaries intact.
    func rollUp(machine: String, before: Date) throws {
        let limit = Calendar.current.startOfDay(for: before)
        while let first = try earliestSample(machine), first < limit {
            let end = min(
                limit, Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: first))!)
            let range = DateInterval(start: Calendar.current.startOfDay(for: first), end: end)
            var hours: [Date: Frame] = [:]
            try visit(range, machine: machine) { frame in
                guard frame.origin == .live, let hour = Calendar.current.dateInterval(of: .hour, for: frame.date)?.start
                else { return }
                hours[hour, default: Frame(machine: machine, date: hour)].merge(frame)
            }
            guard !hours.isEmpty else { break }
            let grouped = hours.map { hour, value -> Frame in
                var frame = value
                frame.origin = .hour
                frame.machine = machine
                frame.id = "hour-\(Int(hour.timeIntervalSince1970))"
                return frame
            }
            try transaction {
                let stmt = try query(
                    "DELETE FROM records WHERE time>=? AND time<? AND machine=? AND kind='live'", range, machine)
                defer { sqlite3_finalize(stmt) }
                guard sqlite3_step(stmt) == SQLITE_DONE else { throw error }
                guard try insert(grouped) == grouped.count else { throw DiaryError("汇总时间重叠，已保留原始记录。") }
            }
        }
    }
    private func earliestSample(_ machine: String) throws -> Date? {
        let stmt = try prepare("SELECT time FROM records WHERE machine=? AND kind='live' ORDER BY time LIMIT 1")
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, machine)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0))
    }
    func merge(_ archive: Archive, excluding local: String) throws -> Int {
        guard archive.format == 1 else { throw DiaryError("无法识别这份 MacDiary 归档。") }
        let rows = archive.records.filter { $0.machine != local }
        guard !rows.isEmpty else { throw DiaryError("归档中没有其他 Mac 的数据。") }
        let devices = Set(rows.map(\.machine))
        guard
            rows.allSatisfy({ row in
                !row.machine.isEmpty && archive.computers[row.machine] != nil && row.date.timeIntervalSince1970 >= 0
                    && row.date < Date().addingTimeInterval(86400)
                    && row.keys.values.allSatisfy { (0...1_000_000_000).contains($0) }
            })
        else { throw DiaryError("归档中的设备或时间无效。") }
        // A Mac may have rolled minutes up to hours since the previous import.
        // Prefer its hourly record over raw samples, regardless of import order.
        return try transaction {
            for id in devices { try register(id, name: archive.computers[id] ?? "Mac") }
            let purge = try prepare("DELETE FROM records WHERE machine=? AND kind='live' AND time>=? AND time<?")
            let exists = try prepare(
                "SELECT 1 FROM records WHERE machine=? AND kind='hour' AND time<=? AND time>? LIMIT 1")
            defer {
                sqlite3_finalize(purge)
                sqlite3_finalize(exists)
            }
            for row in rows where row.origin == .hour {
                sqlite3_reset(purge)
                bind(purge, 1, row.machine)
                sqlite3_bind_double(purge, 2, row.date.timeIntervalSince1970)
                sqlite3_bind_double(purge, 3, row.date.timeIntervalSince1970 + 3600)
                guard sqlite3_step(purge) == SQLITE_DONE else { throw error }
            }
            let count = try insert(rows.filter { $0.origin != .live })
            let raw = rows.filter { row in
                guard row.origin == .live else { return false }
                sqlite3_reset(exists)
                bind(exists, 1, row.machine)
                sqlite3_bind_double(exists, 2, row.date.timeIntervalSince1970)
                sqlite3_bind_double(exists, 3, row.date.timeIntervalSince1970 - 3600)
                return sqlite3_step(exists) == SQLITE_DONE
            }
            return try count + insert(raw)
        }
    }
    func copy(to folder: URL) throws -> DiaryStore {
        let destination = folder.appendingPathComponent("MacDiary.sqlite")
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw DiaryError("该文件夹中已有数据库，请选择一个空文件夹。")
        }
        let other = try DiaryStore(folder: folder)
        guard let backup = sqlite3_backup_init(other.db, "main", db, "main") else { throw other.error }
        let status = sqlite3_backup_step(backup, -1)
        let finish = sqlite3_backup_finish(backup)
        guard status == SQLITE_DONE, finish == SQLITE_OK else { throw other.error }
        return other
    }
}
