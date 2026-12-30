import Darwin
import Foundation
import SQLite3

// PowerLog is grouped by coalition, SystemStats by machine. A PowerLog
// interval must never also contribute bytes to the machine-wide series.
struct HistoryImporter {
    let machine: String
    let cutoff: Date
    let enabled: Set<Section>

    func read() -> (rows: [Frame], notes: [String]) {
        var notes = [String]()
        var rows = [Frame]()
        if enabled.contains(.apps), enabled.contains(.disks) {
            let directory = URL(fileURLWithPath: "/private/var/db/powerlog/Library/BatteryLife", isDirectory: true)
            let archives =
                (try? FileManager.default.contentsOfDirectory(
                    at: directory.appendingPathComponent("Archives"), includingPropertiesForKeys: nil)) ?? []
            let files =
                archives.filter { $0.lastPathComponent.hasSuffix(".PLSQL.gz") }.sorted { $0.path < $1.path } + [
                    directory.appendingPathComponent("CurrentPowerlog.PLSQL")
                ]
            var hours = [Date: Frame]()
            var seen = Set<String>()
            var missing = 0
            for file in files {
                do { try readPowerLog(file, into: &hours, seen: &seen) } catch { missing += 1 }
            }
            rows += hours.values
            notes.append("PowerLog 读取 \(hours.count) 个小时，\(missing) 个文件不可用")
        }
        if !enabled.isDisjoint(with: [.disks, .network, .memory]) {
            do {
                let output = try Command.output(
                    "/usr/sbin/systemstats", ["--dump", "-A", "240"], timeout: 90,
                    filter: [#"/\t(SystemIO|SystemMemory) \{/{keep=1} keep{print} /^\}/{keep=0}"#])
                let system = parseSystem(output)
                rows += system
                notes.append("SystemStats 读取 \(system.count) 个区间")
            } catch { notes.append("SystemStats 不可用或访问受限") }
        }
        if enabled.contains(.events) {
            rows += panicEvents()
            if enabled.contains(.apps) {
                let folders = CrashMonitor.roots.flatMap { [$0, $0.appendingPathComponent("Retired")] }
                var reader = CrashMonitor(since: Date(timeIntervalSince1970: 0), directories: folders)
                let crashes = reader.poll(machine: machine, at: cutoff)
                rows += crashes
                notes.append("应用崩溃报告 \(crashes.count) 条")
            }
        }
        return (rows, notes)
    }

    private func readPowerLog(_ file: URL, into hours: inout [Date: Frame], seen: inout Set<String>) throws {
        var source = file
        var temporary: URL?
        defer { if let temporary { try? FileManager.default.removeItem(at: temporary) } }
        if file.pathExtension == "gz" {
            let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            temporary = path
            guard
                FileManager.default.createFile(atPath: path.path, contents: nil, attributes: [.posixPermissions: 0o600])
            else { throw DiaryError("无法建立临时文件") }
            let handle = try FileHandle(forWritingTo: path)
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
            task.arguments = ["-dc", file.path]
            task.standardOutput = handle
            task.standardError = FileHandle.nullDevice
            try task.run()
            task.waitUntilExit()
            try handle.close()
            guard task.terminationStatus == 0 else { throw DiaryError("PowerLog 归档损坏") }
            source = path
        }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        let location = temporary == nil ? source.path : source.absoluteString + "?immutable=1"
        guard sqlite3_open_v2(location, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            throw DiaryError("PowerLog 不可读")
        }
        let sql = """
            SELECT timestamp,timestampEnd,BundleId,LaunchdName,bytesread,byteswritten
            FROM PLCoalitionAgent_EventInterval_CoalitionInterval WHERE bytesread>0 OR byteswritten>0
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw DiaryError("PowerLog 结构不兼容") }
        defer { sqlite3_finalize(stmt) }
        func field(_ column: Int32) -> String {
            guard let text = sqlite3_column_text(stmt, column) else { return "" }
            return String(cString: text).split(separator: "/").last.map(String.init) ?? ""
        }
        while sqlite3_step(stmt) == SQLITE_ROW {
            let start = sqlite3_column_double(stmt, 0)
            let end = sqlite3_column_double(stmt, 1)
            let bundle = field(2)
            let launch = field(3)
            let r = sqlite3_column_double(stmt, 4)
            let w = sqlite3_column_double(stmt, 5)
            guard end > start, end - start < 32 * 86400, start >= 0, start < cutoff.timeIntervalSince1970,
                seen.insert("\(start)|\(end)|\(bundle)|\(launch)|\(r)|\(w)").inserted
            else { continue }
            let label = bundle.isEmpty ? launch : bundle
            let name = Self.group(label)
            var app = AppUsage(
                name: name, process: launch.isEmpty ? label : launch,
                system: bundle.isEmpty || label.contains("kernel_task"))
            let stop = min(cutoff.timeIntervalSince1970, end)
            var time = start
            while time < stop {
                let hour = Calendar.current.dateInterval(of: .hour, for: Date(timeIntervalSince1970: time))!
                let next = min(stop, hour.end.timeIntervalSince1970)
                guard next > time else { break }
                let share = (next - time) / (end - start)
                app.stats[.read] = max(0, r) * share
                app.stats[.write] = max(0, w) * share
                let id = "power-\(Int(hour.start.timeIntervalSince1970))"
                hours[hour.start, default: Frame(id: id, machine: machine, date: hour.start, origin: .powerLog)]
                    .include(app)
                time = next
            }
        }
    }

    static func group(_ label: String) -> String {
        for (needle, name) in [
            ("openai.codex", "Codex"), ("openai.chat", "ChatGPT"), ("coresimulator", "CoreSimulator"),
            ("kernel_task", "kernel_task"), ("xcode", "Xcode"), ("anthropic.claude", "Claude"), ("cursor", "Cursor"),
            ("apple.safari", "Safari"),
        ] {
            if label.localizedCaseInsensitiveContains(needle) { return name }
        }
        return label.isEmpty ? "未命名进程组" : label
    }

    func parseSystem(_ output: String) -> [Frame] {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var samples = [Date: [String: Double]]()
        var date: Date?
        for line in output.split(separator: "\n") {
            if line.contains("\tSystem") {
                date = fmt.date(from: String(line.prefix(19)))
            } else if line.first == "}" {
                date = nil
            } else if let date, date < cutoff {
                let parts = line.split(separator: "=")
                guard parts.count == 2,
                    let n = Double(parts[1].trimmingCharacters(in: CharacterSet(charactersIn: " ;\r")))
                else { continue }
                let field = parts[0].trimmingCharacters(in: CharacterSet(charactersIn: " \""))
                samples[date, default: [:]][field] = n
            }
        }
        let page = Double(getpagesize())
        var previous = [String: Double]()
        var rows = [Frame]()
        for date in samples.keys.sorted() {
            let s = samples[date]!
            guard let uptime = s["absoluteTime"] ?? s["absolute_time"] else { continue }
            let sameBoot = uptime > (previous["absoluteTime"] ?? previous["absolute_time"] ?? .infinity)
            func delta(_ key: String) -> Double? {
                guard sameBoot, let a = previous[key], let b = s[key], b >= a else { return nil }
                return b - a
            }
            var row = Frame(
                id: "system-\(Int(date.timeIntervalSince1970))", machine: machine, date: date, origin: .systemStats)
            if enabled.contains(.disks) {
                row.stats[.read] = delta("diskBytesRead")
                row.stats[.write] = delta("diskBytesWritten")
            }
            if enabled.contains(.network) {
                row.stats[.down] = delta("networkBytesIn")
                row.stats[.up] = delta("networkBytesOut")
            }
            if enabled.contains(.memory) {
                row.stats[.swapIn] = delta("swapins").map { $0 * page }
                row.stats[.swapOut] = delta("swapouts").map { $0 * page }
                row.stats[.swap] = s["swap_used"]
                row.stats[.swapPeak] = s["swap_used"]
                row.stats[.compressed] = s["compressor_page_count"].map { $0 * page }
                row.stats[.wired] = s["wired_count"].map { $0 * page }
                row.stats[.internalBytes] = s["internal_page_count"].map { $0 * page }
                row.stats[.purgeable] = s["purgeable_count"].map { $0 * page }
                row.stats[.fileBacked] = s["external_page_count"].map { $0 * page }
                row.stats[.freeBytes] = s["free_count"].map { $0 * page }
                row.stats[.swapTotal] = s["swap_total"]
                row.stats[.pageIn] = delta("pageins").map { $0 * page }
                row.stats[.pageOut] = delta("pageouts").map { $0 * page }
                row.stats[.faults] = delta("faults")
                row.stats[.compressedIn] = delta("compressions").map { $0 * page }
                row.stats[.compressedOut] = delta("decompressions").map { $0 * page }
                if let wired = s["wired_count"], let internalPages = s["internal_page_count"],
                    let compressed = s["compressor_page_count"]
                {
                    row.stats[.memory] = max(0, wired + internalPages + compressed - (s["purgeable_count"] ?? 0)) * page
                    row.stats[.memoryPeak] = row.stats[.memory]
                }
            }
            if !row.stats.fields.isEmpty { rows.append(row) }
            previous = s
        }
        return rows
    }

    // Record only the timestamp and a small set of fault categories. Neither
    // report bodies nor the paths in diagnostics are copied into the diary.
    func panicEvents() -> [Frame] {
        let base = URL(fileURLWithPath: "/Library/Logs/DiagnosticReports", isDirectory: true)
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd-HHmmss"
        var result = [Frame]()
        for directory in [base, base.appendingPathComponent("Retired")] {
            let files =
                (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.pathExtension == "panic" || file.lastPathComponent.hasPrefix("panic-full-") {
                let stem = file.lastPathComponent.replacingOccurrences(of: "panic-full-", with: "")
                guard let date = fmt.date(from: String(stem.prefix(17))), date <= Date() else { continue }
                var tags = [String]()
                if let handle = try? FileHandle(forReadingFrom: file) {
                    let snippet = String(decoding: (try? handle.read(upToCount: 8192)) ?? Data(), as: UTF8.self)
                    try? handle.close()
                    tags = ["launchd", "SIGBUS", "NVMe", "watchdog", "GPU Panic"].filter {
                        snippet.localizedCaseInsensitiveContains($0)
                    }
                }
                let event = DiaryEvent("内核崩溃报告", (["系统诊断"] + tags).joined(separator: " · "), warning: true)
                result.append(
                    Frame(id: "panic-\(stem.prefix(17))", machine: machine, date: date, origin: .event, event: event))
            }
        }
        return result
    }
}

// Check directory metadata on existing sample ticks. Only a changed folder
// requires enumeration. Never retain paths, stack traces or report bodies.
struct CrashMonitor {
    private var since: Date
    private var revision: [URL: Date] = [:]
    private var schedule = ProbeSchedule()
    private let directories: [URL]

    static var roots: [URL] {
        [FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports"),
         URL(fileURLWithPath: "/Library/Logs/DiagnosticReports")]
    }

    init(since: Date = Date(), directories: [URL] = CrashMonitor.roots) {
        self.since = since
        self.directories = directories
    }

    mutating func poll(machine: String, at date: Date, force: Bool = false) -> [Frame] {
        guard force || schedule.due(at: date, every: 60, tolerance: 5) else { return [] }
        var rows = [Frame]()
        let fm = FileManager.default
        for root in directories {
            guard let modified = (try? fm.attributesOfItem(atPath: root.path))?[.modificationDate] as? Date,
                modified != revision[root], modified >= since.addingTimeInterval(-1),
                let files = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            else { continue }
            let cutoff = max(since, revision[root]?.addingTimeInterval(-60) ?? since)
            var retry = false
            let fmt = DateFormatter()
            fmt.locale = Locale(identifier: "en_US_POSIX")
            fmt.dateFormat = "yyyy-MM-dd-HHmmss"
            let earliest = fmt.string(from: cutoff)
            for file in files where file.pathExtension == "ips" || file.pathExtension == "crash" {
                let stem = file.deletingPathExtension().lastPathComponent
                guard stem.count > 18, !stem.hasPrefix("panic-") else { continue }
                let raw = String(stem.suffix(17)).replacingOccurrences(of: "_", with: "-")
                guard raw >= earliest, let when = fmt.date(from: raw), when >= cutoff, when <= date else { continue }
                var name = String(stem.dropLast(18))
                if file.pathExtension == "ips" {
                    guard let handle = try? FileHandle(forReadingFrom: file) else { continue }
                    defer { try? handle.close() }
                    guard let bytes = try? handle.read(upToCount: 4096),
                        let header = try? JSONSerialization.jsonObject(with: bytes.prefix { $0 != 10 }) as? [String: Any]
                    else {
                        if date.timeIntervalSince(when) < 120 { retry = true }
                        continue
                    }
                    guard ["309", "109"].contains(header["bug_type"] as? String ?? "") else { continue }
                    name = (header["app_name"] as? String) ?? name
                }
                name = String((name as NSString).lastPathComponent.prefix(128))
                guard !name.isEmpty else { continue }
                let id = "crash-\(Int(when.timeIntervalSince1970))-\(name)"
                rows.append(Frame(id: id, machine: machine, date: when, origin: .event,
                                  event: DiaryEvent("应用崩溃报告", name, warning: true)))
            }
            if !retry { revision[root] = modified }
        }
        return rows
    }
}
