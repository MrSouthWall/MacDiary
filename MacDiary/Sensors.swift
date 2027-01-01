import CryptoKit
import Foundation
import IOKit

enum Registry {
    static func forEach(_ type: String, visit: (io_service_t) -> Void) {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(type), &iterator) == KERN_SUCCESS
        else { return }
        defer { IOObjectRelease(iterator) }
        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            visit(service)
            IOObjectRelease(service)
        }
    }
    static func get(_ service: io_service_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
    static func gpu(into values: inout Values) {
        forEach("IOAccelerator") { service in
            guard let stats = get(service, "PerformanceStatistics") as? [String: Any] else { return }
            func peak(_ metric: Metric, _ raw: Any?) {
                guard let value = (raw as? NSNumber)?.doubleValue, value >= 0 else { return }
                values[metric] = max(values.n(metric), value)
            }
            peak(.gpu, stats["Device Utilization %"] ?? stats["GPU Activity(%)"])
            peak(.renderer, stats["Renderer Utilization %"])
            peak(.tiler, stats["Tiler Utilization %"])
            peak(.gpuAllocated, stats["Alloc system memory"])
            peak(.gpuMemory, stats["In use system memory"])
            peak(.gpuDriver, stats["In use system memory (driver)"])
        }
    }
    static func battery(health: Bool) -> Values {
        var values = Values()
        forEach("AppleSmartBattery") { service in
            guard (get(service, "BatteryInstalled") as? Bool) != false else { return }
            func number(_ key: String) -> Double? { (get(service, key) as? NSNumber)?.doubleValue }
            if let now = number("CurrentCapacity"), let max = number("MaxCapacity"), max > 0 {
                values[.level] = min(now / max * 100, 100)
            }
            values[.charging] = number("IsCharging")
            values[.externalPower] = number("ExternalConnected")
            values[.voltage] = number("Voltage")
            values[.amperage] = (get(service, "Amperage") as? NSNumber).map { Double($0.int32Value) }
            values[.rawCapacity] = number("AppleRawCurrentCapacity")
            if let raw = number("Temperature"), raw > 0, raw < 10000 { values[.batteryTemperature] = raw / 100 }
            guard health else { return }
            values[.fullCapacity] = number("AppleRawMaxCapacity")
            values[.designCapacity] = number("DesignCapacity")
            if let full = values[.fullCapacity] ?? number("MaxCapacity"), let design = values[.designCapacity],
                design > 0, full > 100
            {
                values[.health] = min(full / design * 100, 100)
            }
            values[.cycles] = number("CycleCount")
        }
        return values
    }
    static func thunderbolt() -> Set<String> {
        var names = Set<String>()
        forEach("IOThunderboltSwitch") { service in
            guard let route = get(service, "Route String") as? NSNumber, route.intValue != 0 else { return }
            let model = get(service, "Device Model Name") as? String ?? "Thunderbolt"
            names.insert(
                [get(service, "Device Vendor Name") as? String, model].compactMap { $0 }.joined(separator: " "))
        }
        return names
    }
}

struct DiskCounters {
    let uptime: TimeInterval
    let entry: UInt64
    let values: [String: NSNumber]
    func appendDelta(from old: DiskCounters, into target: inout Values) {
        guard old.entry == entry else { return }
        func delta(_ key: String) -> Double? {
            guard let a = old.values[key]?.uint64Value, let b = values[key]?.uint64Value, b >= a else { return nil }
            return Double(b - a)
        }
        func pair(_ name: String, _ read: Metric, _ write: Metric, total: Metric? = nil, scale: Double = 1) {
            target[read] = delta(name + " (Read)").map { $0 / scale }
            target[write] = delta(name + " (Write)").map { $0 / scale }
            if let total, let a = target[read], let b = target[write] { target[total] = a + b }
        }
        pair("Bytes", .read, .write)
        pair("Errors", .readErrors, .writeErrors, total: .errors)
        pair("Retries", .readRetries, .writeRetries, total: .retries)
        pair("Operations", .readOps, .writeOps)
        pair("Total Time", .readTime, .writeTime, scale: 1e6)
        pair("Latency Time", .readDelay, .writeDelay, scale: 1e6)
        guard let read = target[.readOps], let write = target[.writeOps] else { return }
        if let bytes = target[.read], read > 0 {
            target[.readSize] = bytes / read
            target.fields["_readSize"] = read
        }
        if let bytes = target[.write], write > 0 {
            target[.writeSize] = bytes / write
            target.fields["_writeSize"] = write
        }
        let ops = read + write
        let elapsed = uptime - old.uptime
        if elapsed > 0 {
            target[.iops] = ops / elapsed
            target.fields["_iops"] = elapsed
        }
        if ops > 0, let a = target[.readTime], let b = target[.writeTime] {
            target[.latency] = (a + b) / ops
            target.fields["_latency"] = ops
        }
    }
}

final class DiskReader {
    private var counters = [String: DiskCounters]()
    private struct Metadata {
        var drive: Drive
        var time: Date
    }
    private var metadata = [UInt64: Metadata]()

    static func applySMART(_ data: MDHealth, to drive: inout Drive, at date: Date) {
        let previous = drive.smart?.succeeded
        let capacity = drive.stats[.capacity]
        drive.stats = Values()
        drive.stats[.capacity] = capacity
        if data.stage != 0 {
            let error: String
            if data.stage == 1 {
                error = "SMART 不支持"
            } else {
                let step = data.stage == 2 ? "连接" : data.stage == 3 ? "接口" : "读取"
                error = "SMART " + step + String(format: "失败 (0x%08x)", data.status)
            }
            drive.smart = SMARTStatus(checked: date, succeeded: previous, failure: error)
            return
        }
        drive.smart = SMARTStatus(checked: date, succeeded: date)
        var values = Values()
        if (-30...150).contains(data.temperature) { values[.temperature] = Double(data.temperature) }
        values[.health] = Double(max(0, 100 - data.used))
        values[.wear] = Double(data.used)
        values[.lifeRead] = Double(data.read) * 512_000
        values[.lifeWrite] = Double(data.written) * 512_000
        values[.warning] = Double(data.warning)
        values[.spare] = Double(data.spare)
        values[.spareLimit] = Double(data.threshold)
        values[.hours] = Double(data.hours)
        values[.cycles] = Double(data.cycles)
        values[.unsafe] = Double(data.unsafe)
        values[.mediaErrors] = Double(data.mediaErrors)
        values[.errorLog] = Double(data.errorLog)
        values[.warmMinutes] = Double(data.warmMinutes)
        values[.hotMinutes] = Double(data.hotMinutes)
        values[.hostReads] = Double(data.hostReads)
        values[.hostWrites] = Double(data.hostWrites)
        values[.busyMinutes] = Double(data.busyMinutes)
        values[.capacity] = drive.stats[.capacity]
        drive.stats = values
    }
    private func describe(_ service: io_registry_entry_t, media: io_registry_entry_t) -> Drive? {
        guard let info = Registry.get(service, "Device Characteristics") as? [String: Any],
            let proto = Registry.get(service, "Protocol Characteristics") as? [String: Any],
            let link = proto["Physical Interconnect"] as? String, !link.contains("Virtual")
        else { return nil }
        guard let bsd = Registry.get(media, "BSD Name") as? String else { return nil }
        let model = (info["Product Name"] as? String ?? bsd).trimmingCharacters(in: .whitespaces)
        let vendor = (info["Vendor Name"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let name =
            model.lowercased().hasPrefix(vendor.lowercased()) || vendor.isEmpty ? model : vendor + " " + model
        let location = (proto["Physical Interconnect Location"] as? String) == "Internal" ? "内置" : "外置"
        let serial =
            info["Serial Number"] as? String ?? IORegistryEntrySearchCFProperty(
                service, kIOServicePlane, "USB Serial Number" as CFString, kCFAllocatorDefault,
                IOOptionBits(kIORegistryIterateParents | kIORegistryIterateRecursively)) as? String
        let identity = model + ":" + ((serial?.isEmpty == false ? serial : nil) ?? bsd)
        let id = SHA256.hash(data: Data(identity.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        var drive = Drive(
            id: id, name: name, bsd: bsd, link: location + " · " + link,
            firmware: info["Product Revision Level"] as? String ?? "—")
        drive.stats[.capacity] = (Registry.get(media, "Size") as? NSNumber)?.doubleValue
        return drive
    }
    func snapshot(at date: Date, intervals: SamplingLevel.Intervals) -> [String: Drive] {
        let uptime = ProcessInfo.processInfo.systemUptime
        var current = [String: DiskCounters]()
        var drives = [String: Drive]()
        var connected = [UInt64: Metadata]()
        Registry.forEach("IOBlockStorageDriver") { driver in
            var entry: UInt64 = 0
            var media: io_registry_entry_t = 0
            guard IORegistryEntryGetChildEntry(driver, kIOServicePlane, &media) == 0 else { return }
            defer { IOObjectRelease(media) }
            // Media identity also changes when a removable disk is replaced.
            guard IORegistryEntryGetRegistryEntryID(media, &entry) == KERN_SUCCESS,
                let stats = Registry.get(driver, "Statistics") as? [String: NSNumber]
            else { return }
            var item = metadata[entry]
            let age = date.timeIntervalSince(item?.drive.smart?.checked ?? .distantPast)
            if !(0..<(intervals.smart - intervals.tolerance)).contains(age) {
                var service: io_registry_entry_t = 0
                guard IORegistryEntryGetParentEntry(driver, kIOServicePlane, &service) == 0 else { return }
                defer { IOObjectRelease(service) }
                let age = date.timeIntervalSince(item?.time ?? .distantPast)
                if !(0..<(intervals.diskInfo - intervals.tolerance)).contains(age),
                    var drive = describe(service, media: media) {
                    if let old = item?.drive, old.id == drive.id { drive.smart = old.smart }
                    item = Metadata(drive: drive, time: date)
                }
                guard var fresh = item else { return }
                var result = MDHealth()
                MDReadHealth(service, &result)
                // A failed attempt carries the last success date, never the old metrics.
                Self.applySMART(result, to: &fresh.drive, at: date)
                item = fresh
            }
            guard let item else { return }
            connected[entry] = item
            var drive = item.drive
            let id = drive.id
            let snapshot = DiskCounters(uptime: uptime, entry: entry, values: stats)
            current[id] = snapshot
            if let old = counters[id] { snapshot.appendDelta(from: old, into: &drive.stats) }
            drives[id] = drive
        }
        metadata = connected
        counters = current
        return drives
    }
}

enum Command {
    static func output(_ executable: String, _ args: [String], timeout: Double, filter: [String]? = nil) throws
        -> String
    {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = args
        task.standardError = FileHandle.nullDevice
        let output = Pipe()
        let post = filter.map { _ in Process() }
        if let filter, let post {
            let pipe = Pipe()
            task.standardOutput = pipe
            post.executableURL = URL(fileURLWithPath: "/usr/bin/awk")
            post.arguments = filter
            post.standardInput = pipe
            post.standardOutput = output
            post.standardError = FileHandle.nullDevice
            try post.run()
        } else {
            task.standardOutput = output
        }
        do { try task.run() } catch {
            if let post, post.isRunning { post.terminate() }
            throw error
        }
        let stop = DispatchWorkItem {
            if task.isRunning { task.terminate() }
            if let post, post.isRunning { post.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: stop)
        defer { stop.cancel() }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        post?.waitUntilExit()
        guard task.terminationStatus == 0, post == nil || post?.terminationStatus == 0 else {
            throw DiaryError("\(task.executableURL!.lastPathComponent) 未返回可用统计。")
        }
        return String(decoding: data, as: UTF8.self)
    }
}

private struct TaskCounter {
    let birth: UInt64
    let cpu: Double
    let read: UInt64
    let write: UInt64
}

struct Activity {
    var transitions: [(Date, DiaryEvent)] = []
    var stats = Values()
    var keys: [String: Int] = [:]
    var keyboardByApp = [String: KeyboardSummary]()
    var apps: [String: Values] = [:]
    var running: [Int32: String] = [:]
}

// Only expensive probes are throttled. System counters and activity keep
// the user's configured cadence. Clock corrections must not stall a probe.
struct ProbeSchedule {
    private var last: Date?
    // A delayed timer tick followed by an on-time one should not skip a
    // whole extra sample for a sub-second difference.
    mutating func due(at now: Date, every seconds: TimeInterval, tolerance: TimeInterval = 0) -> Bool {
        if let last, now >= last, now.timeIntervalSince(last) + tolerance < seconds { return false }
        last = now
        return true
    }

    static func interval(_ normal: TimeInterval, away: Bool, lowPower: Bool, thermal: ProcessInfo.ThermalState) -> TimeInterval {
        away || lowPower || thermal == .serious || thermal == .critical ? max(300, normal) : normal
    }
}

extension MDSystem {
    func cpuLoad(since old: MDSystem) -> (percent: Double, ticks: Double)? {
        guard hasCPU, old.hasCPU, user >= old.user, kernel >= old.kernel, nice >= old.nice, idle >= old.idle else {
            return nil
        }
        let used = Double(busy - old.busy)
        let total = used + Double(idle - old.idle)
        return total > 0 ? (used * 100 / total, total) : nil
    }
}

extension MDNetwork {
    // Each reader keeps its own baseline. A menu refresh must never consume a diary delta.
    static func interfaces() -> [String: MDNetwork] {
        withUnsafeTemporaryAllocation(of: MDNetwork.self, capacity: 128) { buffer in
            let count = Int(MDInterfaces(buffer.baseAddress, Int32(buffer.count)))
            var links = [String: MDNetwork](minimumCapacity: count)
            for var link in buffer.prefix(count) {
                let name = withUnsafeBytes(of: &link.name) {
                    String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
                }
                links[name] = link
            }
            return links
        }
    }
}

final class Sensors {
    private var system: MDSystem?
    private var links = [String: MDNetwork]()
    private var previousUptime: TimeInterval?
    private var previousTick: UInt64?
    private var trafficTick: UInt64?
    private var readings: [String: Double]?
    private var thermalAt: Date?
    private var trafficAt: Date?
    private var trafficFailed: Bool?
    #if DIARY_TEST
    var taskFixture: (() -> ([MDTask], TimeInterval))?
    #endif
    private var previousTasks = [Int32: TaskCounter]()
    private var traffic = [Int32: (Double, Double)]()
    private var networkPoll = ProbeSchedule()
    private var thermalPoll = ProbeSchedule()
    private var batteryPoll = ProbeSchedule()
    private var batteryHealth = Values()
    private lazy var taskBuffer = [MDTask](repeating: MDTask(), count: 1024)
    private var thermal = MDThermal()
    private var wasCharging: Double?
    private let disk = DiskReader()

    func read(machine: String, at date: Date, activity: Activity, prefs: Preferences, away: Bool) -> Frame {
        let enabled = prefs.enabled
        var frame = Frame(machine: machine, date: date)
        frame.keys = activity.keys
        frame.keyboardByApp = activity.keyboardByApp.isEmpty ? nil : activity.keyboardByApp
        frame.stats = activity.stats
        var extra = Telemetry()
        let now = MDReadSystem(enabled.contains(.performance), enabled.contains(.memory))
        let info = ProcessInfo.processInfo
        let state = info.thermalState
        let intervals = prefs.samplingLevel.intervals
        let lowPower = info.isLowPowerModeEnabled
        func due(_ schedule: inout ProbeSchedule, every seconds: TimeInterval) -> Bool {
            let period = ProbeSchedule.interval(seconds, away: away, lowPower: lowPower, thermal: state)
            return schedule.due(at: date, every: period, tolerance: period == seconds ? intervals.tolerance : 0)
        }
        if enabled.contains(.performance) {
            if let previous = system, let load = now.cpuLoad(since: previous) {
                frame.stats[.cpu] = load.percent
                frame.stats[.cpuPeak] = load.percent
                frame.stats[.userCPU] = Double(now.user - previous.user) * 100 / load.ticks
                frame.stats[.kernelCPU] = Double(now.kernel - previous.kernel) * 100 / load.ticks
                frame.stats[.niceCPU] = Double(now.nice - previous.nice) * 100 / load.ticks
                frame.stats[.idleCPU] = Double(now.idle - previous.idle) * 100 / load.ticks
            }
            Registry.gpu(into: &frame.stats)
            frame.stats[.thermal] = Double(state.rawValue)
            if due(&thermalPoll, every: intervals.thermal) {
                thermal = MDThermalRead()
                thermalAt = date
                let count = Int(thermal.count)
                readings = withUnsafeBytes(of: &thermal.readings) { buffer in
                    var result = [String: Double]()
                    for var item in buffer.bindMemory(to: MDReading.self).prefix(count) {
                        let key = withUnsafeBytes(of: &item.key) { String(decoding: $0.prefix(4), as: UTF8.self) }
                        result[key] = item.value
                    }
                    return result
                }
            }
            extra.sensors = readings
            extra.thermalAt = thermalAt
            if thermal.cpu > 0 { frame.stats[.temperature] = thermal.cpu }
            if thermal.gpu > 0 { frame.stats[.gpuTemperature] = thermal.gpu }
            if thermal.fan > 0 { frame.stats[.fan] = thermal.fan }
        }
        if enabled.contains(.memory) {
            if now.hasVM {
                frame.stats[.memory] = Double(now.used)
                frame.stats[.memoryPeak] = Double(now.used)
                frame.stats[.compressed] = Double(now.compressed)
                frame.stats[.wired] = Double(now.wired)
                frame.stats[.internalBytes] = Double(now.internalBytes)
                frame.stats[.purgeable] = Double(now.purgeable)
                frame.stats[.freeBytes] = Double(now.freeBytes)
                frame.stats[.fileBacked] = Double(now.fileBacked)
                if let old = system, old.hasVM {
                    func delta(_ a: UInt64, _ b: UInt64) -> Double? { b >= a ? Double(b - a) : nil }
                    frame.stats[.pageIn] = delta(old.pageIn, now.pageIn)
                    frame.stats[.pageOut] = delta(old.pageOut, now.pageOut)
                    frame.stats[.faults] = delta(old.faults, now.faults)
                    frame.stats[.compressedIn] = delta(old.compressedIn, now.compressedIn)
                    frame.stats[.compressedOut] = delta(old.compressedOut, now.compressedOut)
                }
                if let previous = system, previous.hasVM, now.swapIn >= previous.swapIn, now.swapOut >= previous.swapOut
                {
                    frame.stats[.swapIn] = Double(now.swapIn - previous.swapIn)
                    frame.stats[.swapOut] = Double(now.swapOut - previous.swapOut)
                }
            }
            if now.hasSwap {
                frame.stats[.swapTotal] = Double(now.swapTotal)
                frame.stats[.swap] = Double(now.swap)
                frame.stats[.swapPeak] = Double(now.swap)
            }
            if now.pressure > 0 { frame.stats[.pressure] = Double(now.pressure) }
        }
        system = now
        if enabled.contains(.disks) {
            frame.drives = disk.snapshot(at: date, intervals: intervals)
            for drive in frame.drives.values {
                for key in [Metric.read, .write, .errors, .retries, .readOps, .writeOps, .readErrors, .writeErrors,
                            .readRetries, .writeRetries, .readTime, .writeTime, .readDelay, .writeDelay] {
                    if let n = drive.stats[key] { frame.stats.add(key, n) }
                }
            }
        }
        if enabled.contains(.battery) {
            let updateHealth = batteryPoll.due(at: date, every: intervals.batteryHealth, tolerance: intervals.tolerance)
            let values = Registry.battery(health: updateHealth)
            if updateHealth {
                batteryHealth[.health] = values[.health]
                batteryHealth[.cycles] = values[.cycles]
                batteryHealth[.designCapacity] = values[.designCapacity]
                batteryHealth[.fullCapacity] = values[.fullCapacity]
            }
            if !values.fields.isEmpty { frame.stats.merge(batteryHealth) }
            frame.stats.merge(values)
            if let charge = values[.charging] {
                frame.stats[.charges] = wasCharging == 0 && charge == 1 ? 1 : 0
                wasCharging = charge
            }
        }
        if enabled.contains(.network) { network(into: &frame, extra: &extra) }
        if enabled.contains(.apps) {
            for (name, values) in activity.apps {
                frame.include(AppUsage(name: name, process: name, system: false, stats: values))
                if prefs.isAI(name) { frame.stats.add(.ai, values.n(.foreground)) }
            }
            let poll = enabled.contains(.network) && due(&networkPoll, every: intervals.traffic)
            if poll || !enabled.isDisjoint(with: [.performance, .memory, .disks]) {
                tasks(into: &frame, running: activity.running, enabled: enabled, poll: poll)
            }
        }
        if enabled.contains(.network) && enabled.contains(.apps) {
            extra.trafficAt = trafficAt
            extra.trafficFailed = trafficFailed
        }
        if extra.thermalAt != nil || extra.trafficAt != nil || !extra.interfaces.isEmpty { frame.telemetry = extra }
        return frame
    }

    private func network(into frame: inout Frame, extra: inout Telemetry) {
        let next = MDNetwork.interfaces()
        guard !next.isEmpty else { return }
        for (name, link) in next {
            guard let old = links[name] else { continue }
            var stats = Values()
            func add(_ metric: Metric, _ from: UInt64, _ to: UInt64) {
                guard to >= from else { return }
                let delta = Double(to - from)
                stats[metric] = delta
                frame.stats.add(metric, delta)
            }
            add(.down, old.down, link.down)
            add(.up, old.up, link.up)
            add(.packetsIn, old.packetsIn, link.packetsIn)
            add(.packetsOut, old.packetsOut, link.packetsOut)
            add(.errorsIn, old.errorsIn, link.errorsIn)
            add(.errorsOut, old.errorsOut, link.errorsOut)
            add(.drops, old.drops, link.drops)
            if !stats.fields.isEmpty { extra.interfaces[name] = stats }
        }
        links = next
    }
    private func networkByProcess() -> [Int32: (Double, Double)]? {
        guard
            let csv = try? Command.output(
                "/usr/bin/nettop", ["-P", "-L", "1", "-n", "-x", "-J", "bytes_in,bytes_out"], timeout: 4)
        else { return nil }
        var result = [Int32: (Double, Double)]()
        for line in csv.split(separator: "\n").dropFirst() {
            let fields = line.split(separator: ",")
            guard fields.count >= 3, let tail = fields[fields.count - 3].split(separator: ".").last,
                let pid = Int32(tail),
                let down = Double(fields[fields.count - 2]), let up = Double(fields[fields.count - 1])
            else { continue }
            result[pid] = (down, up)
        }
        return result.isEmpty ? nil : result
    }
    private func tasks(
        into frame: inout Frame, running: [Int32: String], enabled: Set<Section>, poll: Bool
    ) {
        // Session activity excludes screen sleep. libproc accumulates CPU
        // throughout that time, so its denominator must use the probe clock.
        var uptime = ProcessInfo.processInfo.systemUptime
        let tick = mach_absolute_time()
        var count = 0
        #if DIARY_TEST
        if let taskFixture {
            (taskBuffer, uptime) = taskFixture()
            count = taskBuffer.count
        }
        #endif
        if count == 0 {
            count = Int(MDTasks(&taskBuffer, Int32(taskBuffer.count)))
            while count < 0 {
                let capacity = min(8192, max(-count, taskBuffer.count * 2))
                taskBuffer = [MDTask](repeating: MDTask(), count: capacity)
                count = Int(MDTasks(&taskBuffer, Int32(capacity)))
            }
        }
        guard count > 0 else { return }
        let seconds = uptime - (previousUptime ?? uptime)
        previousUptime = uptime
        let lastTick = previousTick
        previousTick = tick
        var parents = [Int32: Int32](minimumCapacity: count)
        for task in taskBuffer.prefix(count) { parents[task.pid] = task.parent }
        var next = [Int32: TaskCounter](minimumCapacity: count)
        let newTraffic = poll ? networkByProcess() : nil
        if poll {
            trafficAt = frame.date
            trafficFailed = newTraffic == nil
        }
        let disks = enabled.contains(.disks)
        let cpu = enabled.contains(.performance)
        let memory = enabled.contains(.memory)
        for var task in taskBuffer.prefix(count) {
            let pid = task.pid
            var ancestor = pid
            for _ in 0..<16 {
                if running[ancestor] != nil { break }
                guard let parent = parents[ancestor], parent > 1, parent != ancestor else { break }
                ancestor = parent
            }
            let owner = running[ancestor]
            var read: Double?
            var write: Double?
            var usage: Double?
            var down: Double?
            var up: Double?
            next[pid] = TaskCounter(birth: task.birth, cpu: task.cpuSeconds, read: task.read, write: task.written)
            let bornInInterval = lastTick.map { task.birth > $0 && task.birth <= tick } ?? false
            if let old = previousTasks[pid], old.birth == task.birth {
                if disks {
                    if task.read >= old.read { read = Double(task.read - old.read) }
                    if task.written >= old.write { write = Double(task.written - old.write) }
                }
                if cpu, seconds > 0 { usage = max(0, (task.cpuSeconds - old.cpu) * 100 / seconds) }
                if let result = newTraffic?[pid], let before = traffic[pid] {
                    down = max(0, result.0 - before.0)
                    up = max(0, result.1 - before.1)
                }
            } else {
                // A PID may have been reused since the last, less frequent nettop run.
                traffic.removeValue(forKey: pid)
                if bornInInterval {
                    if disks { read = Double(task.read); write = Double(task.written) }
                    if cpu, seconds > 0 { usage = task.cpuSeconds * 100 / seconds }
                }
            }
            if down == nil, let result = newTraffic?[pid], let start = trafficTick,
                task.birth > start, task.birth <= tick {
                (down, up) = result
            }
            // Most system tasks are idle. Avoid strings and metric dictionaries
            // for them while keeping their counters for subsequent deltas.
            guard
                owner != nil || pid == 0 || (memory && task.memory >= 64_000_000)
                    || (usage ?? 0) >= 0.5 || (read ?? 0) > 0 || (write ?? 0) > 0
                    || (down ?? 0) > 0 || (up ?? 0) > 0
            else { continue }
            let process = withUnsafeBytes(of: &task.name) {
                String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            var values = Values()
            values[.cpu] = usage
            values[.read] = read
            values[.write] = write
            values[.down] = down
            values[.up] = up
            if memory {
                values[.memory] = Double(task.memory)
                values[.memoryPeak] = Double(task.memory)
            }
            frame.includeConcurrent(AppUsage(name: owner ?? process, process: process, system: owner == nil, stats: values))
        }
        if let newTraffic {
            traffic = newTraffic
            trafficTick = tick
        }
        previousTasks = next
    }
}
