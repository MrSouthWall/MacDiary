import Foundation

extension Checks {
    static func coverage() throws {
        try testCPU()
        try testHealth()
        try testIntervals()
        try testReports()
        print("PASS  concurrent helpers / screen-off CPU / SMART refresh failure and recovery / weighted I/O / timeline / extended archives / crash headers")
    }

    private static func testCPU() throws {
        var config = Preferences(prefs)
        config.enabled = [.apps, .performance, .memory]
        func task(_ pid: Int32, _ seconds: Double, _ bytes: UInt64) -> MDTask {
            var item = MDTask()
            item.pid = pid
            item.birth = UInt64(pid)
            item.cpuSeconds = seconds
            item.memory = bytes
            withUnsafeMutableBytes(of: &item.name) { $0.copyBytes(from: "Helper".utf8) }
            return item
        }
        let first = task(41, 1, 100)
        let old = task(41, 7, 100)
        let new = task(42, 1, 200)
        for order in [[old, new], [new, old]] {
            for active in [60.0, 15, 0] {
                let sensors = Sensors()
                var activity = Activity()
                activity.running = [41: "App", 42: "App"]
                activity.stats[.awake] = active
                sensors.taskFixture = { ([first], 1000) }
                _ = sensors.read(machine: "test", at: now, activity: activity, prefs: config, away: false)
                sensors.taskFixture = { (order, 1060) }
                // The wall clock moves backwards. The sample clock still advances by a minute.
                let frame = sensors.read(machine: "test", at: now.addingTimeInterval(-1), activity: activity,
                                         prefs: config, away: active < 60)
                let v = frame.groups["App"]!.stats
                precondition(v[.cpu] == 10 && v[.memory] == 300 && v[.memoryPeak] == 300)
                precondition(v[.down] == nil && v[.write] == nil)
                sensors.taskFixture = { ([task(41, 10, 100), task(42, 7, 200)], 1120) }
                let both = sensors.read(machine: "test", at: now, activity: activity, prefs: config, away: false)
                precondition(both.groups["App"]?.stats[.cpu] == 15)
            }
        }
    }

    private static func testHealth() throws {
        var disk = Drive(id: "disk", name: "Example", bsd: "disk1", link: "External", firmware: "A")
        disk.stats[.capacity] = 5e11
        var health = MDHealth()
        health.used = 3
        health.temperature = 32
        health.written = 100
        health.hostWrites = 88
        DiskReader.applySMART(health, to: &disk, at: now)
        precondition(disk.stats[.health] == 97 && disk.stats[.hostWrites] == 88)
        var frame = Frame(machine: "test", date: now, drives: [disk.id: disk])
        var alerts = Alerts()
        let config = Preferences(prefs)
        _ = alerts.evaluate(frame, devices: [], prefs: config)
        var delayed = frame
        delayed.stats[.sampleSpan] = 180
        let late = alerts.evaluate(delayed, devices: [], prefs: config)
        precondition(late.contains { $0.title == "采样延迟" })
        var failed = MDHealth()
        failed.stage = 2
        failed.status = 0xe00002be
        frame.date.addTimeInterval(300)
        DiskReader.applySMART(failed, to: &disk, at: frame.date)
        precondition(disk.smart?.failure?.contains("e00002be") == true && disk.smart?.succeeded == now)
        precondition(disk.stats[.capacity] == 5e11 && disk.stats[.health] == nil && disk.stats[.lifeWrite] == nil)
        frame.drives[disk.id] = disk
        let warnings = alerts.evaluate(frame, devices: [], prefs: config)
        precondition(warnings.count == 1 && warnings.first?.warning == true)
        let repeated = alerts.evaluate(frame, devices: [], prefs: config)
        precondition(repeated.isEmpty)
        health.used = 4
        frame.date.addTimeInterval(300)
        DiskReader.applySMART(health, to: &disk, at: frame.date)
        frame.drives[disk.id] = disk
        let recovery = alerts.evaluate(frame, devices: [], prefs: config)
        precondition(disk.smart?.failure == nil && disk.smart?.succeeded == frame.date)
        precondition(recovery.contains { $0.title == "SMART 已恢复" } && recovery.contains { $0.title == "硬盘剩余寿命下降" })
    }

    private static func testIntervals() throws {
        func disk(_ t: Double, _ reads: Int, _ ms: Int) -> DiskCounters {
            DiskCounters(uptime: t, entry: 1, values: [
                "Bytes (Read)": NSNumber(value: reads * 4096),
                "Bytes (Write)": 0,
                "Operations (Read)": NSNumber(value: reads), "Operations (Write)": 0,
                "Total Time (Read)": NSNumber(value: ms * 1_000_000), "Total Time (Write)": 0,
            ])
        }
        let start = disk(10, 0, 0)
        let next = disk(11, 1, 10)
        var a = Values()
        var b = Values()
        next.appendDelta(from: start, into: &a)
        disk(20, 10, 19).appendDelta(from: next, into: &b)
        a.merge(b)
        precondition(a[.iops] == 1 && a[.readOps] == 10 && a[.latency] == 1.9 && a[.readTime] == 19)
        precondition(a[.readSize] == 4096 && a[.writeSize] == nil)
        precondition(a[.readDelay] == nil && a[.readErrors] == nil)
        let root = temp.appendingPathComponent("crashes")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let date = now.addingTimeInterval(-10)
        let stem = Fmt.date(date, "yyyy-MM-dd-HHmmss")
        try Data("{\"app_name\":\"Example\",\"bug_type\":\"309\"}\nprivate details".utf8)
            .write(to: root.appendingPathComponent("Example-" + stem + ".ips"))
        try Data("{\"bug_type\":\"123\"}\n".utf8).write(to: root.appendingPathComponent("Other-" + stem + ".ips"))
        var monitor = CrashMonitor(since: date.addingTimeInterval(-60), directories: [root])
        let found = monitor.poll(machine: "local", at: now)
        precondition(found.count == 1 && found[0].event?.detail == "Example")
        let again = monitor.poll(machine: "local", at: now.addingTimeInterval(65))
        precondition(again.isEmpty)
    }

    private static func testReports() throws {
        let store = try DiaryStore(folder: temp.appendingPathComponent("telemetry"))
        try store.register("test", name: "Test")
        let date = cal.startOfDay(for: now).addingTimeInterval(-86400 * 45 + 3600)
        var frame = Frame(machine: "test", date: date)
        var net = Values()
        net[.up] = 31
        net[.down] = 51
        frame.stats[.userCPU] = 24
        frame.telemetry = Telemetry(interfaces: ["en0": net], sensors: ["Tp00": 44, "F0Ac": 1100],
                                    thermalAt: date, trafficAt: date, trafficFailed: false)
        let moment = Frame(id: "app-test", machine: "test", date: date.addingTimeInterval(0.375), origin: .event,
                           event: DiaryEvent("切入前台", "Example"))
        try store.record(frame, events: [moment])
        frame.id = "b"
        frame.date.addTimeInterval(90)
        frame.telemetry?.sensors = ["Tp00": 55, "F0Ac": 1200]
        try store.record(frame, events: [])
        try store.cacheCompletedHour(at: date.addingTimeInterval(3600), machine: "test")
        let range = Period.all.interval()
        let overview = try store.report(range, machine: "test", section: .overview)
        precondition(overview.events.isEmpty)
        let eventPage = try store.events(range, machine: "test", limit: 2, activityOffset: 0)
        precondition(eventPage.count == 1 && eventPage.first?.date == moment.date)
        for section in [Section.network, .performance, .overview] {
            let report = try store.report(range, machine: "test", section: section)
            precondition(report.total.telemetry?.interfaces["en0"]?[.up] == 62)
            precondition(report.total.telemetry?.sensors?["Tp00"] == 55)
        }
        try store.rollUp(machine: "test", before: now)
        let url = temp.appendingPathComponent("new.json")
        try Writer.export(store: store, range: range, machine: nil, format: 1, to: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let archive = try decoder.decode(Archive.self, from: Data(contentsOf: url))
        let target = try DiaryStore(folder: temp.appendingPathComponent("target"))
        _ = try target.merge(archive, excluding: "different")
        let rows = try target.load(range)
        precondition(rows.count == 2 && rows.last?.date == moment.date && rows.first?.origin == .hour)
        precondition(rows.first?.telemetry?.interfaces["en0"]?[.down] == 102)
        let csv = Writer.csv(rows)
        precondition(csv.contains("\"interface\"") && csv.contains("\"sensor\"") && csv.contains("userCPU"))
    }
}

extension Checks {
    // Real read-only probes, synthetic dates, no input hooks or production DB.
    @MainActor static func telemetry() throws {
        let store = try DiaryStore(folder: temp.appendingPathComponent("probe"))
        var config = Preferences(prefs)
        config.samplingLevel = .standard
        config.enabled = Set(Section.modules).subtracting([.keyboard, .mouse])
        let counter = ActivityCounter()
        counter.start(config.enabled)
        defer { counter.stop() }
        let monitor = DeviceWatch()
        monitor.start()
        defer { monitor.stop() }
        let sensors = Sensors()
        var baseline = Set<String>()
        let start = cal.startOfDay(for: now).addingTimeInterval(-86400)
        for step in 0..<5 {
            try autoreleasepool {
                let at = start.addingTimeInterval(Double(step * 300))
                if step == 1 {
                    counter.observe("Fixture", pid: -10, change: .activated, regular: true, at: at)
                    counter.observe("Fixture", pid: -10, change: .activated, regular: true, at: at)
                }
                var activity = counter.take()
                // Keep the real libproc counters and real probe clock. Only
                // simulate the absence of screen time, without sleeping the Mac.
                activity.running[ProcessInfo.processInfo.processIdentifier] = "Test process"
                if step == 2 { activity.stats[.awake] = 0 }
                if step == 1 {
                    precondition(activity.transitions.count == 1 && activity.apps["Fixture"]?[.switches] == 1)
                }
                let frame = sensors.read(machine: "test", at: at, activity: activity, prefs: config, away: step == 2)
                try store.record(frame, events: [])
                let loaded = try store.lastLive("test")!
                if step == 2 {
                    guard loaded.stats[.awake] == 0, let cpu = loaded.groups["Test process"]?.stats[.cpu], cpu > 0 else {
                        throw DiaryError("无亮屏时间时丢失了真实进程 CPU")
                    }
                    print("PASS  live libproc CPU while simulated screen time is zero")
                }
                let smart = Set(loaded.drives.values.filter {
                    $0.smart?.succeeded == at && $0.stats[.health] != nil && $0.stats[.lifeWrite] != nil
                }.map(\.id))
                if step == 0 { baseline = smart }
                print("round=\(step + 1) disks=\(loaded.drives.count) freshSMART=\(smart.count)"
                      + " sensors=\(loaded.telemetry?.sensors?.count ?? 0) interfaces=\(loaded.telemetry?.interfaces.count ?? 0)"
                      + " deviceNotifications=\(monitor.detected) nettop=\(loaded.telemetry?.trafficFailed == false)")
                guard !baseline.isEmpty, smart.isSuperset(of: baseline) else { throw DiaryError("SMART 未连续刷新") }
                precondition(loaded.stats[.keys] == nil && loaded.stats[.clicks] == nil)
                if step > 0 {
                    let cpu = [Metric.userCPU, .kernelCPU, .niceCPU, .idleCPU].reduce(0.0) { $0 + loaded.stats.n($1) }
                    guard abs(cpu - 100) < 0.01, loaded.stats[.wired] != nil else {
                        throw DiaryError("第 \(step + 1) 轮 CPU 分项和 \(cpu)，固定内存可用 \(loaded.stats[.wired] != nil)")
                    }
                    let interfaces = loaded.telemetry?.interfaces ?? [:]
                    precondition(!interfaces.isEmpty && interfaces.values.reduce(0.0) { $0 + $1.n(.up) } == loaded.stats[.up])
                    precondition(loaded.drives.values.allSatisfy { $0.stats[.readOps] != nil && $0.stats[.iops] != nil })
                }
            }
            // Give the system time to advance its CPU tick counters.
            if step < 4 { Thread.sleep(forTimeInterval: 1.5) }
        }
        let rows = try store.load(Period.all.interval())
        precondition(rows.count == 5)
        let csv = Writer.csv(rows)
        precondition(csv.contains("\"smart\"") && csv.contains("\"interface\"") && csv.contains("readOps"))
        print("PASS  real hardware / five SMART refreshes / fresh timestamps / SQLite / CSV")
    }
}
