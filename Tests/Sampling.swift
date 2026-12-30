import Darwin
import Foundation
import SQLite3

extension Checks {
    private struct Cost {
        let process: Double
        let children: Double
        let peakRSS: Int
        let written: UInt64

        init() throws {
            var local = rusage()
            var helpers = rusage()
            var io = rusage_info_v2()
            let result = withUnsafeMutablePointer(to: &io) { pointer in
                pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(getpid(), RUSAGE_INFO_V2, $0)
                }
            }
            guard result == 0, getrusage(RUSAGE_SELF, &local) == 0, getrusage(RUSAGE_CHILDREN, &helpers) == 0 else {
                throw DiaryError("读取测试进程资源消耗失败。")
            }
            func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1e6 }
            process = seconds(local.ru_utime) + seconds(local.ru_stime)
            children = seconds(helpers.ru_utime) + seconds(helpers.ru_stime)
            peakRSS = local.ru_maxrss
            written = io.ri_diskio_byteswritten
        }
    }

    // Read after timing, so reporting the stored payload size cannot affect the write measurement.
    private static func storedBytes(_ url: URL) throws -> Int64 {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
            sqlite3_prepare_v2(db, "SELECT sum(length(payload)) FROM records", -1, &stmt, nil) == SQLITE_OK,
            sqlite3_step(stmt) == SQLITE_ROW
        else { throw DiaryError("无法统计采样正文大小。") }
        return sqlite3_column_int64(stmt, 0)
    }

    // Only the dates passed to the scheduler advance faster than real time.
    // Sensors, nettop, process grouping, compression and SQLite are all real.
    // Use a fresh process per run so the peak RSS and child CPU totals are isolated.
    @MainActor static func samplingCost(_ level: SamplingLevel) throws {
        var config = Preferences(prefs)
        config.enabled = Set(Section.modules).subtracting([.keyboard, .mouse])
        config.samplingLevel = level
        let counter = ActivityCounter()
        counter.start(config.enabled)
        defer { counter.stop() }
        let sensors = Sensors()
        var crashes = CrashMonitor()
        var alerts = Alerts()
        let interval = level.intervals.sample
        let ticks = level.intervals.samplesPerHour
        let start = cal.date(from: DateComponents(year: 2025, month: 1, day: 6, hour: 9))!
        let path = temp.appendingPathComponent("sampling")
        let url = try DiaryStore(folder: path).url
        func fileSize() throws -> Int {
            guard let size = try fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber else {
                throw DiaryError("无法读取数据库大小。")
            }
            return size.intValue
        }
        let emptySize = try fileSize()
        // Establish the initial counter baselines outside the measurement.
        _ = sensors.read(machine: "test", at: start, activity: counter.take(), prefs: config, away: false)
        var walSize = 0
        var traffic = 0
        var reduced = 0
        var processCount = 0
        let before = try Cost()
        try autoreleasepool {
            let store = try DiaryStore(folder: path, create: false)
            for index in 1...ticks {
                // Space out real probes even in the accelerated test.
                Thread.sleep(forTimeInterval: 0.05)
                try autoreleasepool {
                    let time = start.addingTimeInterval(Double(index) * interval)
                    let frame = sensors.read(
                        machine: "test", at: time, activity: counter.take(), prefs: config, away: false)
                    let events = alerts.evaluate(frame, devices: [], prefs: config, trackConnections: false)
                    _ = crashes.poll(machine: "test", at: time)
                    try store.record(
                        frame,
                        events: events.map {
                            Frame(machine: "test", date: time, origin: .event, event: $0)
                        })
                    if frame.apps.values.contains(where: { $0.stats[.down] != nil }) { traffic += 1 }
                    if frame.stats.n(.thermal) >= 2 || ProcessInfo.processInfo.isLowPowerModeEnabled { reduced += 1 }
                    processCount += frame.apps.count
                }
            }
            // SQLite can recycle WAL space after a checkpoint. This is a file size, not cumulative I/O.
            let wal = URL(fileURLWithPath: store.url.path + "-wal")
            walSize = try withExtendedLifetime(store) {
                try wal.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            }
        }
        let after = try Cost()
        let bytes = try fileSize() - emptySize
        let payloadSize = try storedBytes(url)
        let process = after.process - before.process
        let children = after.children - before.children
        guard processCount > 0, traffic > 0, children > 0, bytes > 0 else {
            throw DiaryError("本轮未取得完整的进程、应用流量或数据库数据，请检查测试环境。")
        }
        print(
            "level=\(level.rawValue) samples=\(ticks) traffic=\(traffic) reduced=\(reduced)"
                + " avgProcesses=\(processCount / ticks) mainCPU=\(process) childCPU=\(children)"
                + " totalCPU=\(process + children) peakRSS=\(after.peakRSS)"
                + " payloadBytes=\(payloadSize) walFileBytes=\(walSize)"
                + " dbGrowth=\(bytes) processWrites=\(after.written - before.written)")
    }
}
