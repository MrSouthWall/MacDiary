import Foundation
import SQLite3

extension Checks {
    // Recreate the previous WAL layout and exercise both migration paths.
    static func storageChecks() throws {
        let time = cal.startOfDay(for: now).addingTimeInterval(12 * 3600)
        let range = DateInterval(start: time, duration: 120)
        var minute = sample(time)
        minute.telemetry = Telemetry(interfaces: ["en0": minute.stats], sensors: ["Tp00": 43.25], thermalAt: time)
        let activity = Frame(id: "app-1", machine: "local", date: time.addingTimeInterval(0.125),
                             origin: .event, event: DiaryEvent("切入前台", "Editor"))
        let alert = Frame(machine: "local", date: time.addingTimeInterval(0.5),
                          origin: .event, event: DiaryEvent("测试", warning: true))
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let expected = try encoder.encode([minute, activity, alert])
        for busy in [false, true] {
            let folder = temp.appendingPathComponent(busy ? "shared" : "upgrade")
            let url = try autoreleasepool {
                let writer = try DiaryStore(folder: folder)
                try writer.record(minute, events: [activity, alert])
                return writer.url
            }
            var legacy: OpaquePointer?
            guard sqlite3_open(url.path, &legacy) == SQLITE_OK else { throw DiaryError("无法打开旧库测试副本。") }
            defer { sqlite3_close(legacy) }
            let schema = """
                PRAGMA journal_mode=DELETE;
                PRAGMA page_size=4096;
                VACUUM;
                PRAGMA journal_mode=WAL;
                DROP INDEX by_event_time;
                CREATE INDEX by_machine_time_kind ON records(machine,time,kind);
                CREATE INDEX by_event_time_payload ON records(time,machine,payload) WHERE kind='event';
                CREATE INDEX by_live ON records(machine,time) WHERE kind='live';
                """
            guard sqlite3_exec(legacy, schema, nil, nil, nil) == SQLITE_OK else { throw DiaryError("构造旧库失败。") }
            if !busy {
                sqlite3_close(legacy)
                legacy = nil
            }
            let store = try DiaryStore(folder: folder, create: false)
            var inspect: OpaquePointer?
            defer { sqlite3_close(inspect) }
            guard sqlite3_open_v2(url.path, &inspect, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
                throw DiaryError("无法打开迁移后的测试库。")
            }
            func scalar(_ sql: String) throws -> String {
                var stmt: OpaquePointer?
                defer { sqlite3_finalize(stmt) }
                guard sqlite3_prepare_v2(inspect, sql, -1, &stmt, nil) == SQLITE_OK, sqlite3_step(stmt) == SQLITE_ROW
                else { throw DiaryError("无法查询迁移后的测试库。") }
                return String(cString: sqlite3_column_text(stmt, 0))
            }
            let size = try scalar("PRAGMA page_size")
            let journal = try scalar("PRAGMA journal_mode")
            let integrity = try scalar("PRAGMA integrity_check")
            let indexes = try scalar("SELECT group_concat(name,',') FROM (SELECT name FROM sqlite_master WHERE type='index' AND tbl_name='records' ORDER BY name)")
            precondition(integrity == "ok" && journal == "wal" && indexes == "by_event_time,by_time_kind")
            let space = try url.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity ?? 0
            precondition(size == (busy || space < 64 * 1024 * 1024 ? "4096" : "1024"))
            let copy = try store.copy(to: temp.appendingPathComponent("copy-" + size + "-" + String(busy)))
            for db in [store, copy] {
                let actual = try encoder.encode(db.load(range))
                let events = try db.events(range, machine: nil)
                let switches = try db.events(range, machine: "local", activityOffset: 0)
                precondition(actual == expected && events.map(\.id) == [alert.id] && switches.map(\.id) == [activity.id])
            }
            // An encoding error after one INSERT must roll the whole sample back.
            let next = sample(time.addingTimeInterval(60))
            var invalid = alert
            invalid.stats[.cpu] = .nan
            do {
                try store.record(next, events: [invalid])
                preconditionFailure("invalid sample committed")
            } catch is EncodingError {}
            let reader = try DiaryStore(reading: url)
            let rolledBack = try reader.load(range)
            try store.record(next, events: [])
            let committed = try reader.load(range)
            precondition(rolledBack.count == 3 && committed.count == 4 && committed.last?.id == next.id)
        }
        print("PASS  4 KiB WAL upgrade / busy fallback / integrity / relocation / full payload / rollback and immediate visibility")
    }
}
