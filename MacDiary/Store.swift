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

// A connection stays on its owning queue. Only the recorder opens a writer.
final class DiaryStore {
    private var db: OpaquePointer?
    private var currentHour: Date?
    private var pendingHour: Frame?
    private var pendingCount = 0
    private let decoder = JSONDecoder()
    private var insertStatement: OpaquePointer?
    private lazy var recordEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        // Keep repeated metric names in a stable order for LZFSE.
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()
    private(set) var revision = 0
    private let cancelled: () -> Bool
    private let publish: ((CacheEntry) -> Void)?
    let url: URL
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    static var defaultFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(
            "MacDiary", isDirectory: true)
    }
    convenience init(folder: URL, create: Bool = true) throws {
        try self.init(folder: folder, create: create, pageSize: 1024)
    }

    private init(folder: URL, create: Bool, pageSize: Int) throws {
        cancelled = { false }
        publish = nil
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
        try configurePages(pageSize)
        try execute(
            """
            PRAGMA journal_mode=WAL;
            PRAGMA synchronous=NORMAL;
            PRAGMA secure_delete=ON;
            BEGIN IMMEDIATE;
            CREATE TABLE IF NOT EXISTS records (
              machine TEXT NOT NULL, id TEXT NOT NULL, time REAL NOT NULL, kind TEXT NOT NULL,
              payload BLOB NOT NULL, PRIMARY KEY(machine,id)
            ) WITHOUT ROWID;
            CREATE INDEX IF NOT EXISTS by_time_kind ON records(time,kind);
            DROP INDEX IF EXISTS by_time;
            DROP INDEX IF EXISTS by_machine;
            DROP INDEX IF EXISTS by_machine_time_kind;
            DROP INDEX IF EXISTS by_live;
            DROP INDEX IF EXISTS by_event_time_payload;
            CREATE INDEX IF NOT EXISTS by_event_time ON records((id GLOB 'app-*'),time) WHERE kind='event';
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
            CREATE TABLE IF NOT EXISTS daily (
              machine TEXT NOT NULL, time REAL NOT NULL, until REAL NOT NULL,
              summary BLOB NOT NULL, payload BLOB NOT NULL, PRIMARY KEY(machine,time)
            ) WITHOUT ROWID;
            CREATE TRIGGER IF NOT EXISTS day_added AFTER INSERT ON records WHEN NEW.kind!='event'
            BEGIN
              DELETE FROM daily WHERE machine IN (NEW.machine,'') AND time<=NEW.time
                AND time>NEW.time-172800 AND until>NEW.time;
            END;
            CREATE TRIGGER IF NOT EXISTS day_removed AFTER DELETE ON records WHEN OLD.kind!='event'
            BEGIN
              DELETE FROM daily WHERE machine IN (OLD.machine,'') AND time<=OLD.time
                AND time>OLD.time-172800 AND until>OLD.time;
            END;
            CREATE TABLE IF NOT EXISTS app_months (
              machine TEXT NOT NULL, time REAL NOT NULL, until REAL NOT NULL,
              summary BLOB NOT NULL, payload BLOB, PRIMARY KEY(machine,time)
            ) WITHOUT ROWID;
            CREATE TRIGGER IF NOT EXISTS app_month_added AFTER INSERT ON records WHEN NEW.kind!='event'
            BEGIN
              DELETE FROM app_months WHERE machine IN (NEW.machine,'') AND time<=NEW.time
                AND time>NEW.time-2764800 AND until>NEW.time;
            END;
            CREATE TRIGGER IF NOT EXISTS app_month_removed AFTER DELETE ON records WHEN OLD.kind!='event'
            BEGIN
              DELETE FROM app_months WHERE machine IN (OLD.machine,'') AND time<=OLD.time
                AND time>OLD.time-2764800 AND until>OLD.time;
            END;
            COMMIT;
            """)
        // Retain the old checkpoint budget in bytes even with smaller pages.
        let pages = max(1, 4_096_000 / (try integerPragma("page_size")))
        guard sqlite3_wal_autocheckpoint(db, pages) == SQLITE_OK else { throw error }
    }

    // A WAL frame writes a whole page even for a single index key. A new file
    // can select its page size directly. Repacking an existing one requires a
    // transactional VACUUM outside WAL. Bound that one-off cost on startup.
    private func configurePages(_ size: Int) throws {
        let count = try integerPragma("page_count")
        if count == 0 {
            try execute("PRAGMA page_size=\(size)")
            return
        }
        let current = try integerPragma("page_size")
        guard current > size, Int64(count) * Int64(current) <= 8 * 1024 * 1024,
            let space = try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
            space >= 64 * 1024 * 1024,
            let records = try? prepare("SELECT machine,id,time,kind,payload FROM records LIMIT 0")
        else { return }
        sqlite3_finalize(records)
        // Don't wait for other open connections. Busy or low-space stores
        // can keep their current pages and still use the lighter indexes.
        sqlite3_busy_timeout(db, 0)
        defer { sqlite3_busy_timeout(db, 3000) }
        guard let journal = try? prepare("PRAGMA journal_mode=DELETE") else { return }
        let switched = sqlite3_step(journal) == SQLITE_ROW
            && String(cString: sqlite3_column_text(journal, 0)) == "delete"
        sqlite3_finalize(journal)
        if switched { try? execute("PRAGMA page_size=\(size); VACUUM;") }
    }

    private func integerPragma(_ name: String) throws -> Int32 {
        let stmt = try prepare("PRAGMA " + name)
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { throw error }
        return sqlite3_column_int(stmt, 0)
    }

    init(
        reading url: URL, cancelled: @escaping () -> Bool = { false },
        publish: @escaping (CacheEntry) -> Void = { _ in }
    ) throws {
        self.url = url
        self.cancelled = cancelled
        self.publish = publish
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            let problem = error
            sqlite3_close(db)
            db = nil
            throw problem
        }
        sqlite3_busy_timeout(db, 1000)
        sqlite3_progress_handler(
            db, 1000,
            { context in
                let store = Unmanaged<DiaryStore>.fromOpaque(context!).takeUnretainedValue()
                return store.cancelled() ? 1 : 0
            }, Unmanaged.passUnretained(self).toOpaque())
    }

    func snapshot<T>(_ operation: (DiaryStore) throws -> T) throws -> T {
        try execute("BEGIN")
        defer { try? execute("ROLLBACK") }
        return try operation(self)
    }
    deinit {
        sqlite3_finalize(insertStatement)
        sqlite3_close_v2(db)
    }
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
        revision &+= 1
        let stmt = try insertStatement ?? prepare("INSERT OR IGNORE INTO records VALUES(?,?,?,?,?)")
        insertStatement = stmt
        defer {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }
        var inserted = 0
        for row in rows {
            let bytes = try (recordEncoder.encode(row) as NSData).compressed(using: .lzfse)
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
    private func decode(_ stmt: OpaquePointer) throws -> Frame {
        try decode(Frame.self, from: stmt)
    }
    private func decode<T: Decodable>(_ type: T.Type, from stmt: OpaquePointer, column: Int32 = 0) throws -> T {
        guard let blob = sqlite3_column_blob(stmt, column) else { throw error }
        let bytes = NSData(
            bytesNoCopy: UnsafeMutableRawPointer(mutating: blob), length: Int(sqlite3_column_bytes(stmt, column)),
            freeWhenDone: false)
        return try decoder.decode(type, from: bytes.decompressed(using: .lzfse) as Data)
    }

    // Fold new samples as they arrive. A restart midway through the hour
    // or a cleared range will fail the coverage check and use the raw rows.
    func record(_ sample: Frame, events: [Frame]) throws {
        let count = try save([sample] + events)
        try cacheCompletedHour(at: sample.date, machine: sample.machine)
        guard let currentHour, count == events.count + 1 else { return }
        if pendingHour == nil {
            pendingHour = Frame(machine: sample.machine, date: currentHour, origin: .hour)
        }
        pendingHour?.merge(sample)
        pendingCount += 1
    }

    private func cachedHour(_ interval: DateInterval, machine: String) throws -> Frame? {
        guard interval.duration == 3600 else { return nil }
        let stmt = try query("SELECT payload FROM hourly WHERE time=?1 AND machine=?3", interval, machine)
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW, let row = try? decode(stmt),
            row.machine == machine, row.date == interval.start, row.origin == .hour
        else { return nil }
        return row
    }

    // Cache just-completed hours for charts. The original minute records stay
    // available for replay and exports. Triggers evict a stale cache on edits.
    func cacheCompletedHour(at now: Date, machine: String) throws {
        guard let hour = Calendar.current.dateInterval(of: .hour, for: now)?.start, hour != currentHour else { return }
        let starting = currentHour == nil
        let first = currentHour ?? hour.addingTimeInterval(-3600)
        currentHour = hour
        defer {
            pendingHour = nil
            pendingCount = 0
        }
        guard first < hour else { return }
        let interval = DateInterval(start: first, duration: 3600)
        // A restart in the same hour should not replay and overwrite a valid summary.
        if starting, try cachedHour(interval, machine: machine) != nil { return }
        let count = try query(
            "SELECT count(*) FROM records INDEXED BY by_time_kind WHERE time>=? AND time<? AND machine=? AND kind='live'", interval, machine)
        defer { sqlite3_finalize(count) }
        guard sqlite3_step(count) == SQLITE_ROW else { throw error }
        let expected = Int(sqlite3_column_int64(count, 0))
        sqlite3_reset(count)
        guard expected > 0 else { return }
        var frame = Frame(machine: machine, date: first, origin: .hour)
        if let pendingHour, pendingHour.date == first, pendingHour.machine == machine, pendingCount == expected {
            frame = pendingHour
        } else {
            try visit(interval, machine: machine, samplesOnly: true) { row in
                if row.origin == .live { frame.merge(row) }
            }
        }
        let bytes = try (recordEncoder.encode(frame) as NSData).compressed(using: .lzfse)
        let stmt = try prepare("INSERT OR REPLACE INTO hourly VALUES(?,?,?)")
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, machine)
        sqlite3_bind_double(stmt, 2, first.timeIntervalSince1970)
        sqlite3_bind_blob(stmt, 3, bytes.bytes, Int32(bytes.length), Self.transient)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw error }
    }

    // The time index already includes (machine,id), the WITHOUT ROWID primary key.
    // For range reads, explicitly prefer it over scanning all blobs for one machine.
    func visit(
        _ range: DateInterval, machine: String?, useHours: Bool = false, samplesOnly: Bool = false,
        groupedHours: Bool = false,
        _ receive: (Frame) throws -> Void
    )
        throws
    {
        let condition = "time>=?1 AND time<?2" + (machine == nil ? "" : " AND machine=?3")
        // WITHOUT ROWID looks up the large primary row before testing an
        // ordinary payload query's filters. Read only the covering index
        // until the hour cache has excluded the superseded minutes.
        let payload = "(SELECT payload FROM records p WHERE p.machine=r.machine AND p.id=r.id)"
        let projection = groupedHours ? ",kind='hour'" : ""
        var sql = "SELECT " + payload + " AS payload, time" + projection + " FROM records r INDEXED BY by_time_kind WHERE " + condition
        if samplesOnly { sql += " AND kind!='event'" }
        if useHours {
            sql += """
                 AND (kind!='live' OR NOT EXISTS (
                     SELECT 1 FROM hourly h WHERE h.machine=r.machine AND h.time<=r.time AND h.time>r.time-3600
                       AND h.time>=?1 AND h.time+3600<=?2
                 ))
                 UNION ALL SELECT payload,time\(groupedHours ? ",1" : "") FROM hourly WHERE \(condition) AND time+3600<=?2
                """
        }
        let stmt = try query(sql + " ORDER BY time", range, machine)
        defer { sqlite3_finalize(stmt) }
        while true {
            if cancelled() { throw CancellationError() }
            let result = sqlite3_step(stmt)
            if result == SQLITE_DONE { break }
            guard result == SQLITE_ROW else { throw error }
            try autoreleasepool {
                if groupedHours, sqlite3_column_int(stmt, 2) == 1 {
                    let row = try decode(GroupTotals.self, from: stmt)
                    if row.rolledApps != nil {
                        try receive(row.frame)
                        return
                    }
                }
                try receive(decode(stmt))
            }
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
            "SELECT machine,id,time,kind FROM records INDEXED BY by_time_kind WHERE time>=? AND time<? AND kind!='event'"
                + (machine == nil ? "" : " AND machine=?") + " ORDER BY time", range, machine)
        defer { sqlite3_finalize(stmt) }
        var result = [Frame]()
        while true {
            if cancelled() { throw CancellationError() }
            let status = sqlite3_step(stmt)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { throw error }
            let machine = String(cString: sqlite3_column_text(stmt, 0))
            let id = String(cString: sqlite3_column_text(stmt, 1))
            let date = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2))
            guard let kind = Frame.Origin(rawValue: String(cString: sqlite3_column_text(stmt, 3))) else { continue }
            result.append(Frame(id: id, machine: machine, date: date, origin: kind))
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
            "SELECT payload FROM records INDEXED BY by_time_kind WHERE time>=? AND time<? AND machine=? AND kind IN ('event','powerLog') ORDER BY time DESC",
            range, key.machine)
        defer { sqlite3_finalize(stmt) }
        var rows = [Frame]()
        while sqlite3_step(stmt) == SQLITE_ROW { rows.append(try decode(stmt)) }
        return rows
    }
    func firstLive(_ machine: String) throws -> Date? {
        let stmt = try prepare(
            "SELECT time FROM records INDEXED BY by_time_kind WHERE machine=? AND kind IN ('live','hour') ORDER BY time LIMIT 1")
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, machine)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0))
    }
    @discardableResult func remove(_ range: DateInterval, machine: String?) throws -> Int {
        revision &+= 1
        pendingHour = nil
        pendingCount = 0
        let sql = "DELETE FROM records INDEXED BY by_time_kind WHERE time>=? AND time<?" + (machine == nil ? "" : " AND machine=?")
        let stmt = try query(sql, range, machine)
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw error }
        let count = Int(sqlite3_changes(db))
        try execute("PRAGMA wal_checkpoint(TRUNCATE)")
        return count
    }
    // Keep event timestamps and imported source boundaries intact.
    func rollUp(machine: String, before: Date) throws {
        while try rollUpHour(machine: machine, before: before) != nil {}
    }

    // One transaction per hour lets the recorder yield to incoming samples
    // between chunks, even if a machine has months of overdue maintenance.
    func rollUpHour(machine: String, before: Date) throws -> Date? {
        let calendar = Calendar.current
        guard let first = try earliestSample(machine), first < calendar.startOfDay(for: before),
            let interval = calendar.dateInterval(of: .hour, for: first)
        else { return nil }
        let id = "hour-\(Int(interval.start.timeIntervalSince1970))"
        var frame = Frame(id: id, machine: machine, date: interval.start, origin: .hour)
        if let hour = try cachedHour(interval, machine: machine) {
            frame = hour
            frame.id = id
        } else {
            try visit(interval, machine: machine, samplesOnly: true) { row in
                if row.origin == .live { frame.merge(row) }
            }
        }
        try transaction {
            let stmt = try query(
                "DELETE FROM records INDEXED BY by_time_kind WHERE time>=? AND time<? AND machine=? AND kind='live'", interval, machine)
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw error }
            guard try insert([frame]) == 1 else { throw DiaryError("汇总时间重叠，已保留原始记录。") }
        }
        return interval.start
    }

    func lastLive(_ machine: String) throws -> Frame? {
        let stmt = try prepare("SELECT payload FROM records INDEXED BY by_time_kind WHERE machine=? AND kind='live' ORDER BY time DESC LIMIT 1")
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, machine)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return try decode(stmt)
    }

    private func earliestSample(_ machine: String) throws -> Date? {
        let stmt = try prepare("SELECT time FROM records INDEXED BY by_time_kind WHERE machine=? AND kind='live' ORDER BY time LIMIT 1")
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, machine)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0))
    }
    func merge(_ archive: Archive, excluding local: String) throws -> Int {
        guard archive.format == 1 else { throw DiaryError("无法识别这份 MacDiary 归档。") }
        let rows = archive.records.filter { $0.machine != local }.map { input -> Frame in
            guard let fraction = input.event?.archiveSubsecond, (0..<1).contains(fraction) else { return input }
            var row = input
            row.date = Date(timeIntervalSince1970: floor(input.date.timeIntervalSince1970) + fraction)
            row.event?.archiveSubsecond = nil
            return row
        }
        guard !rows.isEmpty else { throw DiaryError("归档中没有其他 Mac 的数据。") }
        let devices = Set(rows.map(\.machine))
        guard
            rows.allSatisfy({ row in
                !row.machine.isEmpty && archive.computers[row.machine] != nil && row.date.timeIntervalSince1970 >= 0
                    && row.date < Date().addingTimeInterval(86400)
                    && (row.keyboardByApp?.values.allSatisfy { $0.isValid } ?? true)
                    && row.keys.values.allSatisfy { (0...1_000_000_000).contains($0) }
            })
        else { throw DiaryError("归档中的设备或时间无效。") }
        // A Mac may have rolled minutes up to hours since the previous import.
        // Prefer its hourly record over raw samples, regardless of import order.
        return try transaction {
            for id in devices { try register(id, name: archive.computers[id] ?? "Mac") }
            let purge = try prepare("DELETE FROM records INDEXED BY by_time_kind WHERE machine=? AND kind='live' AND time>=? AND time<?")
            let exists = try prepare(
                "SELECT 1 FROM records INDEXED BY by_time_kind WHERE machine=? AND kind='hour' AND time<=? AND time>? LIMIT 1")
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
        // SQLite backup into a WAL database requires matching page sizes.
        let other = try DiaryStore(folder: folder, create: true, pageSize: Int(try integerPragma("page_size")))
        guard let backup = sqlite3_backup_init(other.db, "main", db, "main") else { throw other.error }
        let status = sqlite3_backup_step(backup, -1)
        let finish = sqlite3_backup_finish(backup)
        guard status == SQLITE_DONE, finish == SQLITE_OK else { throw other.error }
        return other
    }
}

// A cache entry is disposable. Minute replay, export and permanent hourly
// retention always read the source records. The empty machine key is the
// chronologically merged view, not a sum of device-specific last readings.
extension DiaryStore {
    enum CachePeriod: String {
        case day = "daily"
        case month = "app_months"
        var component: Calendar.Component { self == .day ? .day : .month }
    }
    struct CacheEntry {
        let period: CachePeriod
        let machine: String
        let interval: DateInterval
        let summary: NSData
        let payload: NSData?
    }

    func saveCache(_ entry: CacheEntry) throws {
        // A concurrent list request must never discard an already built detail index.
        let table = entry.period.rawValue
        let sql =
            entry.payload == nil
            ? """
            INSERT INTO \(table) VALUES(?,?,?,?,?)
            ON CONFLICT(machine,time) DO UPDATE SET until=excluded.until, summary=excluded.summary,
              payload=CASE WHEN until=excluded.until THEN payload ELSE NULL END
            """
            : "INSERT OR REPLACE INTO \(table) VALUES(?,?,?,?,?)"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, entry.machine)
        sqlite3_bind_double(stmt, 2, entry.interval.start.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 3, entry.interval.end.timeIntervalSince1970)
        sqlite3_bind_blob(stmt, 4, entry.summary.bytes, Int32(entry.summary.length), Self.transient)
        if let payload = entry.payload {
            sqlite3_bind_blob(stmt, 5, payload.bytes, Int32(payload.length), Self.transient)
        }
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw error }
    }

    // Skip missing dates with index seeks. Inspect cache keys only, never
    // deserialize the payloads of days that were already prepared.
    func missingPeriod(_ period: CachePeriod, before date: Date, machine: String) throws -> DateInterval? {
        let samples = try prepare(
            "SELECT time FROM records INDEXED BY by_time_kind WHERE machine=? AND time<? AND kind!='event' ORDER BY time DESC LIMIT 1")
        defer { sqlite3_finalize(samples) }
        let existing = try prepare(
            "SELECT 1 FROM \(period.rawValue) WHERE machine=? AND time=? AND until=? AND payload IS NOT NULL")
        defer { sqlite3_finalize(existing) }
        bind(samples, 1, machine)
        bind(existing, 1, machine)
        let calendar = Calendar.current
        var cursor = date
        while true {
            sqlite3_reset(samples)
            sqlite3_bind_double(samples, 2, cursor.timeIntervalSince1970)
            let status = sqlite3_step(samples)
            if status == SQLITE_DONE { return nil }
            guard status == SQLITE_ROW else { throw error }
            let time = Date(timeIntervalSince1970: sqlite3_column_double(samples, 0))
            guard let day = calendar.dateInterval(of: period.component, for: time), day.start < cursor else {
                return nil
            }
            sqlite3_reset(existing)
            sqlite3_bind_double(existing, 2, day.start.timeIntervalSince1970)
            sqlite3_bind_double(existing, 3, day.end.timeIntervalSince1970)
            let hit = sqlite3_step(existing)
            if hit == SQLITE_DONE { return day }
            guard hit == SQLITE_ROW else { throw error }
            cursor = day.start
        }
    }

    private enum Content {
        case summary, groups, processes, ranking
        init(_ section: Section) {
            switch section {
            case .overview, .year, .keyboard, .mouse, .battery: self = .summary
            case .apps: self = .processes
            default: self = .groups
            }
        }
    }

    // Rankings can skip the process dictionaries in the daily payload.
    private struct GroupTotals: Decodable {
        var id: String
        var origin: Frame.Origin
        var machine: String
        var date: Date
        var stats: Values
        var drives: [String: Drive]
        var keys: [String: Int]
        var keyboardByApp: [String: KeyboardSummary]?
        var rolledApps: [String: AppUsage]?
        var loadByForegroundApp: [String: Values]?
        var telemetry: Telemetry?
        var frame: Frame {
            Frame(
                id: id, machine: machine, date: date, origin: origin, stats: stats, drives: drives, keys: keys, keyboardByApp: keyboardByApp,
                telemetry: telemetry, rolledApps: rolledApps, loadByForegroundApp: loadByForegroundApp)
        }
    }

    private func cachedDay(_ interval: DateInterval, machine: String?, content: Content) throws -> Frame? {
        let column = content == .summary ? "summary" : "payload"
        let stmt = try query(
            "SELECT \(column) FROM daily WHERE time=? AND until=? AND machine=?", interval, machine ?? "")
        defer { sqlite3_finalize(stmt) }
        let status = sqlite3_step(stmt)
        if status == SQLITE_DONE { return nil }
        guard status == SQLITE_ROW else { throw error }
        // A damaged or outdated cache must not hide the original history.
        if content == .groups || content == .ranking {
            return try? decode(GroupTotals.self, from: stmt).frame
        }
        return try? decode(stmt)
    }

    private func day(_ interval: DateInterval, machine: String?, content: Content, complete: Bool) throws -> Frame {
        if complete, let saved = try cachedDay(interval, machine: machine, content: content) { return saved }
        var day = Frame(machine: machine ?? "", date: interval.start)
        // Old databases may not have a single cached day yet. The application
        // list can roll up grouped hours without rebuilding every process first.
        try visit(interval, machine: machine, useHours: true, samplesOnly: true, groupedHours: content == .ranking) {
            day.merge($0)
        }
        if content == .ranking { return day }
        let overview = day.summary()
        if complete {
            let encoder = JSONEncoder()
            let entry = CacheEntry(
                period: .day, machine: machine ?? "", interval: interval,
                summary: try (encoder.encode(overview) as NSData).compressed(using: .lzfse),
                payload: try (encoder.encode(day) as NSData).compressed(using: .lzfse))
            if let publish { publish(entry) } else { try saveCache(entry) }
        }
        return content == .summary ? overview : day
    }

    // Seek directly to the next populated calendar interval, even in "all".
    // Match both local boundaries across timezone and daylight saving changes.
    private func visitPeriods(
        _ period: CachePeriod, in range: DateInterval, machine: String?, calendar: Calendar,
        _ receive: (DateInterval, Bool) throws -> Void
    ) throws {
        let stmt = try query(
            "SELECT time FROM records INDEXED BY by_time_kind WHERE time>=? AND time<? AND kind!='event'"
                + (machine == nil ? "" : " AND machine=?") + " ORDER BY time LIMIT 1", range, machine)
        defer { sqlite3_finalize(stmt) }
        let now = Date()
        var position = range.start
        while position < range.end {
            if cancelled() { throw CancellationError() }
            sqlite3_bind_double(stmt, 1, position.timeIntervalSince1970)
            let status = sqlite3_step(stmt)
            if status == SQLITE_DONE { return }
            guard status == SQLITE_ROW else { throw error }
            let date = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0))
            sqlite3_reset(stmt)
            guard let bucket = calendar.dateInterval(of: period.component, for: date), bucket.end > position else {
                throw DiaryError("无法确定这条记录的日期。")
            }
            let interval = DateInterval(start: max(position, bucket.start), end: min(range.end, bucket.end))
            try autoreleasepool { try receive(interval, interval == bucket && bucket.end <= now) }
            position = bucket.end
        }
    }

    private func visitDays(
        _ range: DateInterval, machine: String?, content: Content, calendar: Calendar,
        _ receive: (Frame) -> Void
    ) throws {
        try visitPeriods(.day, in: range, machine: machine, calendar: calendar) { interval, complete in
            try receive(day(interval, machine: machine, content: content, complete: complete))
        }
    }

    // Monthly totals answer the list. Keep the day axis (including days
    // without this app) separate from the much larger per-app histories.
    private struct AppMonth: Codable {
        var total: Frame
        var days: [Frame] = []
    }
    private struct History: Codable {
        var points: [Int: Values] = [:]
        var processes: [AppUsage] = []
    }
    private struct SelectedHistory: Decodable {
        static let selection = CodingUserInfoKey(rawValue: "app")!
        struct Name: CodingKey {
            let stringValue: String
            var intValue: Int? { nil }
            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }
        let history: History
        init(from decoder: Decoder) throws {
            guard let name = decoder.userInfo[Self.selection] as? String else { throw DiaryError("未选择应用") }
            let container = try decoder.container(keyedBy: Name.self)
            history = try container.decode(History.self, forKey: Name(stringValue: name))
        }
    }

    private func cachedMonth(
        _ interval: DateInterval, machine: String?, selected: String?
    ) throws -> (AppMonth, History)? {
        let columns = selected == nil ? "summary" : "summary,payload"
        let stmt = try query(
            "SELECT \(columns) FROM app_months WHERE time=? AND until=? AND machine=?", interval, machine ?? "")
        defer { sqlite3_finalize(stmt) }
        let status = sqlite3_step(stmt)
        if status == SQLITE_DONE { return nil }
        guard status == SQLITE_ROW else { throw error }
        guard let month = try? decode(AppMonth.self, from: stmt) else { return nil }
        guard let selected, month.total.groups[selected] != nil else { return (month, History()) }
        decoder.userInfo[SelectedHistory.selection] = selected
        defer { decoder.userInfo[SelectedHistory.selection] = nil }
        guard let item = try? decode(SelectedHistory.self, from: stmt, column: 1) else { return nil }
        return (month, item.history)
    }

    // Build process histories only during background maintenance or drill-down.
    // A partial month is read directly and never published as a whole month.
    private func makeMonth(
        _ interval: DateInterval, machine: String?, calendar: Calendar, complete: Bool, selected: String?,
        prepareDetails: Bool
    ) throws -> (AppMonth, History) {
        var month = AppMonth(total: Frame(machine: machine ?? "", date: interval.start))
        var histories = [String: History]()
        let details = selected != nil || prepareDetails
        let content: Content = details ? .processes : complete ? .ranking : .groups
        try visitDays(interval, machine: machine, content: content, calendar: calendar) { day in
            if details {
                for (name, app) in day.groups where complete || name == selected {
                    histories[name, default: History()].points[month.days.count] = app.stats
                }
            }
            var row = day
            if !details { row.apps = [:] }
            month.total.merge(row)
            month.total.date = row.date
            row.apps = [:]
            row.rolledApps = nil
            row.loadByForegroundApp = nil
            month.days.append(row)
        }
        for app in month.total.apps.values where complete || app.name == selected {
            histories[app.name, default: History()].processes.append(app)
        }
        month.total.apps = [:]
        month.total.loadByForegroundApp = nil
        if complete && !month.days.isEmpty {
            if cancelled() { throw CancellationError() }
            let encoder = JSONEncoder()
            let entry = CacheEntry(
                period: .month, machine: machine ?? "", interval: interval,
                summary: try (encoder.encode(month) as NSData).compressed(using: .lzfse),
                payload: details ? try (encoder.encode(histories) as NSData).compressed(using: .lzfse) : nil)
            if let publish { publish(entry) } else { try saveCache(entry) }
        }
        return (month, selected.flatMap { histories[$0] } ?? History())
    }

    func prepareAppMonth(_ interval: DateInterval, machine: String) throws {
        let calendar = Calendar.current
        guard interval.end <= Date(), interval == calendar.dateInterval(of: .month, for: interval.start) else { return }
        _ = try makeMonth(
            interval, machine: machine, calendar: calendar, complete: true, selected: nil, prepareDetails: true)
    }

    func applicationReport(
        _ range: DateInterval, machine: String?, selected: String?, calendar: Calendar = .current,
        completedMonth: ((Date) -> Void)? = nil
    ) throws -> Report {
        var result = Report([])
        try visitPeriods(.month, in: range, machine: machine, calendar: calendar) { interval, complete in
            let saved = complete ? try cachedMonth(interval, machine: machine, selected: selected) : nil
            let (month, history) =
                try saved
                ?? makeMonth(
                    interval, machine: machine, calendar: calendar, complete: complete, selected: selected,
                    prepareDetails: false)
            result.total.merge(month.total)
            result.total.date = month.total.date
            for app in history.processes { result.total.include(app) }
            for (index, var day) in month.days.enumerated() {
                if let selected, var app = month.total.groups[selected], let values = history.points[index] {
                    app.stats = values
                    day.rolledApps = [selected: app]
                }
                result.days[day.date] = day
                result.rows.append(day)
            }
            if saved == nil { completedMonth?(interval.start) }
        }
        result.groups = result.total.groups
        return result
    }

    private func summaryReport(_ range: DateInterval, machine: String?, section: Section, calendar: Calendar) throws
        -> Report
    {
        var report = Report([])
        try visitPeriods(.month, in: range, machine: machine, calendar: calendar) { interval, complete in
            if complete, let (cached, _) = try cachedMonth(interval, machine: machine, selected: nil) {
                report.total.merge(cached.total.summary())
                report.total.date = cached.total.date
                for day in cached.days {
                    report.days[day.date] = day
                    report.rows.append(day)
                }
            } else {
                try visitDays(interval, machine: machine, content: .summary, calendar: calendar) {
                    report.appendDay($0, section: section)
                }
            }
        }
        return report
    }

    // Keep frequent app changes out of the overview and load their timeline in pages.
    func events(_ range: DateInterval, machine: String?, limit: Int? = nil, activityOffset: Int? = nil) throws -> [Frame] {
        let stmt = try query(
            "SELECT payload FROM records WHERE time>=? AND time<? AND kind='event'"
                + " AND (id GLOB 'app-*')=" + (activityOffset == nil ? "0" : "1")
                + (machine == nil ? "" : " AND machine=?") + " ORDER BY time DESC"
                + (limit.map { " LIMIT \($0)" } ?? (activityOffset == nil ? "" : " LIMIT -1"))
                + (activityOffset.map { " OFFSET \(max(0, $0))" } ?? ""), range, machine)
        defer { sqlite3_finalize(stmt) }
        var result = [Frame]()
        while true {
            if cancelled() { throw CancellationError() }
            let status = sqlite3_step(stmt)
            if status == SQLITE_DONE { return result }
            guard status == SQLITE_ROW else { throw error }
            result.append(try autoreleasepool { try decode(stmt) })
        }
    }

    func report(
        _ range: DateInterval, machine: String?, section: Section, hourly: Bool = false,
        calendar: Calendar = .current
    ) throws -> Report {
        if section == .settings { return Report([]) }
        if section == .replay { return Report(try timeline(range, machine: machine), timeline: true) }
        if section == .events {
            var report = Report([])
            report.events = try events(range, machine: machine)
            return report
        }
        var report = Report([])
        let content = Content(section)
        if (section == .year || !hourly && section == .overview) && range.duration > 32 * 86400 {
            report = try summaryReport(range, machine: machine, section: section, calendar: calendar)
        } else if section == .year || (!hourly && range.duration > 3 * 86400) {
            try visitDays(range, machine: machine, content: content, calendar: calendar) { row in
                report.appendDay(row, section: section)
            }
        } else {
            let hours = range.duration > 90000 || Date().timeIntervalSince(range.start) > 4 * 3600
            try visit(range, machine: machine, useHours: hours, samplesOnly: true, groupedHours: content == .summary) {
                frame in
                report.appendSample(content == .summary ? frame.summary() : frame, section: section, calendar: calendar)
            }
        }
        report.groups = report.total.groups
        if section == .overview { report.events = try events(range, machine: machine, limit: 4) }
        return report
    }
}

extension DiaryStore {
    // Only the keyboard page can opt into this projection. No replay event or
    // derived count is inserted into the diary, its daily cache or an archive.
    func keyboardReport(
        _ range: DateInterval, machine: String?, local: String, source: KeyboardStatisticsSource,
        history: KeyDiaryDatabase, hourly: Bool = false, calendar: Calendar = .current
    ) throws -> Report {
        let useHistory = source == .history || (source == .combined && (machine == nil || machine == local))
        let replay = useHistory ? try history.statistics(in: range, calendar: calendar, cancelled: cancelled) : []
        if source == .history { return Report(replay) }
        if replay.isEmpty {
            return try report(range, machine: machine, section: .keyboard, hourly: hourly, calendar: calendar)
        }

        var localHours = [Date: Frame]()
        var rows = [Frame]()
        try visit(range, machine: machine, useHours: true, samplesOnly: true, groupedHours: true) { sample in
            guard sample.hasKeyboardActivity || sample.stats.n(.repeats) > 0 else { return }
            var counts = Values()
            for metric in [Metric.keys, .left, .right, .shortcuts, .repeats] { counts[metric] = sample.stats[metric] }
            let input = Frame(machine: sample.machine, date: sample.date, stats: counts,
                              keys: sample.keys, keyboardByApp: sample.keyboardByApp)
            if sample.machine == local, let hour = calendar.dateInterval(of: .hour, for: sample.date)?.start {
                localHours[hour, default: Frame(machine: local, date: hour)].merge(input)
            } else {
                rows.append(input)
            }
        }
        for hour in replay {
            if localHours[hour.date] != nil {
                localHours[hour.date]?.includeReplayHour(hour)
            } else {
                rows.append(hour)
            }
        }
        rows.append(contentsOf: localHours.values)
        return Report(rows.sorted { $0.date < $1.date })
    }
}
