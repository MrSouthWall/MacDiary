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
    static func gpu() -> Double? {
        var result: Double?
        forEach("IOAccelerator") { service in
            guard let stats = get(service, "PerformanceStatistics") as? [String: Any],
                let usage = (stats["Device Utilization %"] ?? stats["GPU Activity(%)"]) as? NSNumber
            else { return }
            result = max(result ?? 0, usage.doubleValue)
        }
        return result
    }
    static func battery() -> Values {
        var values = Values()
        forEach("AppleSmartBattery") { service in
            guard (get(service, "BatteryInstalled") as? Bool) != false else { return }
            func number(_ key: String) -> Double? { (get(service, key) as? NSNumber)?.doubleValue }
            if let now = number("CurrentCapacity"), let max = number("MaxCapacity"), max > 0 {
                values[.level] = min(now / max * 100, 100)
            }
            if let full = number("AppleRawMaxCapacity") ?? number("MaxCapacity"), let design = number("DesignCapacity"),
                design > 0, full > 100
            {
                values[.health] = min(full / design * 100, 100)
            }
            values[.cycles] = number("CycleCount")
            values[.charging] = number("IsCharging")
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

private struct DiskCounters {
    let entry: UInt64
    let values: [String: NSNumber]
    func difference(_ key: String, _ old: DiskCounters) -> Double {
        guard old.entry == entry, let now = values[key], let before = old.values[key] else { return 0 }
        return max(0, now.doubleValue - before.doubleValue)
    }
}

final class DiskReader {
    private var counters = [String: DiskCounters]()
    private var health = [String: (time: Date, stats: Values, entry: UInt64)]()
    private func smart(_ service: io_service_t) -> Values {
        var data = MDHealth()
        var values = Values()
        guard MDReadHealth(service, &data) else { return values }
        if (-30...150).contains(data.temperature) { values[.temperature] = Double(data.temperature) }
        values[.health] = Double(max(0, 100 - data.used))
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
        return values
    }
    func snapshot(at date: Date) -> [String: Drive] {
        var current = [String: DiskCounters]()
        var drives = [String: Drive]()
        Registry.forEach("IOBlockStorageDriver") { driver in
            var service: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(driver, kIOServicePlane, &service) == 0 else { return }
            defer { IOObjectRelease(service) }
            guard let info = Registry.get(service, "Device Characteristics") as? [String: Any],
                let proto = Registry.get(service, "Protocol Characteristics") as? [String: Any],
                let link = proto["Physical Interconnect"] as? String, !link.contains("Virtual"),
                let stats = Registry.get(driver, "Statistics") as? [String: NSNumber]
            else { return }
            var media: io_registry_entry_t = 0
            guard IORegistryEntryGetChildEntry(driver, kIOServicePlane, &media) == 0 else { return }
            defer { IOObjectRelease(media) }
            guard let bsd = Registry.get(media, "BSD Name") as? String else { return }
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
            var entry: UInt64 = 0
            IORegistryEntryGetRegistryEntryID(driver, &entry)
            if health[id]?.entry != entry || date.timeIntervalSince(health[id]?.time ?? .distantPast) >= 300 {
                health[id] = (date, smart(service), entry)
            }
            drive.stats = health[id]?.stats ?? Values()
            drive.stats[.capacity] = (Registry.get(media, "Size") as? NSNumber)?.doubleValue
            let snapshot = DiskCounters(entry: entry, values: stats)
            current[id] = snapshot
            if let old = counters[id], old.entry == entry {
                func delta(_ key: String) -> Double { snapshot.difference(key, old) }
                func both(_ key: String) -> Double { delta(key + " (Read)") + delta(key + " (Write)") }
                drive.stats[.read] = delta("Bytes (Read)")
                drive.stats[.write] = delta("Bytes (Write)")
                drive.stats[.errors] = both("Errors")
                drive.stats[.retries] = both("Retries")
                let ops = both("Operations")
                if ops > 0 { drive.stats[.latency] = both("Total Time") / ops / 1e6 }
            }
            drives[id] = drive
        }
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
        let post = Process()
        if let filter {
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
            if post.isRunning { post.terminate() }
            throw error
        }
        let stop = DispatchWorkItem {
            if task.isRunning { task.terminate() }
            if post.isRunning { post.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: stop)
        defer { stop.cancel() }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        if filter != nil { post.waitUntilExit() }
        guard task.terminationStatus == 0, filter == nil || post.terminationStatus == 0 else {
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
    var stats = Values()
    var keys: [String: Int] = [:]
    var apps: [String: Values] = [:]
    var running: [Int32: String] = [:]
}

final class Sensors {
    private var system: MDSystem?
    private var links = [String: (UInt64, UInt64)]()
    private var previousTasks = [Int32: TaskCounter]()
    private var traffic = [Int32: (Double, Double)]()
    private var lastNetwork = Date.distantPast
    private var lastThermal = Date.distantPast
    private var thermal = MDThermal()
    private var wasCharging: Double?
    private let disk = DiskReader()

    func read(machine: String, at date: Date, activity: Activity, prefs: Preferences) -> Frame {
        let enabled = prefs.enabled
        var frame = Frame(machine: machine, date: date)
        frame.keys = activity.keys
        frame.stats = activity.stats
        let interval = frame.stats.n(.awake)
        let now = MDReadSystem()
        if enabled.contains(.performance) {
            if let previous = system, now.hasCPU && previous.hasCPU,
                now.busy >= previous.busy && now.idle >= previous.idle
            {
                let busy = Double(now.busy - previous.busy)
                let all = busy + Double(now.idle - previous.idle)
                if all > 0 {
                    frame.stats[.cpu] = busy * 100 / all
                    frame.stats[.cpuPeak] = frame.stats[.cpu]
                }
            }
            frame.stats[.gpu] = Registry.gpu()
            frame.stats[.thermal] = Double(ProcessInfo.processInfo.thermalState.rawValue)
            if date.timeIntervalSince(lastThermal) >= 60 {
                thermal = MDThermalRead()
                lastThermal = date
            }
            if thermal.cpu > 0 { frame.stats[.temperature] = thermal.cpu }
            if thermal.gpu > 0 { frame.stats[.gpuTemperature] = thermal.gpu }
            if thermal.fan > 0 { frame.stats[.fan] = thermal.fan }
        }
        if enabled.contains(.memory) {
            if now.hasVM {
                frame.stats[.memory] = Double(now.used)
                frame.stats[.memoryPeak] = Double(now.used)
                frame.stats[.compressed] = Double(now.compressed)
                if let previous = system, previous.hasVM, now.swapIn >= previous.swapIn, now.swapOut >= previous.swapOut
                {
                    frame.stats[.swapIn] = Double(now.swapIn - previous.swapIn)
                    frame.stats[.swapOut] = Double(now.swapOut - previous.swapOut)
                }
            }
            if now.hasSwap {
                frame.stats[.swap] = Double(now.swap)
                frame.stats[.swapPeak] = Double(now.swap)
            }
            if now.pressure > 0 { frame.stats[.pressure] = Double(now.pressure) }
        }
        system = now
        if enabled.contains(.disks) {
            frame.drives = disk.snapshot(at: date)
            for drive in frame.drives.values {
                for key in [Metric.read, .write, .errors, .retries] {
                    if let n = drive.stats[key] { frame.stats.add(key, n) }
                }
            }
        }
        if enabled.contains(.battery) {
            let values = Registry.battery()
            frame.stats.merge(values)
            if let charge = values[.charging] {
                frame.stats[.charges] = wasCharging == 0 && charge == 1 ? 1 : 0
                wasCharging = charge
            }
        }
        if enabled.contains(.network) { network(into: &frame) }
        if enabled.contains(.apps) {
            for (name, values) in activity.apps {
                frame.include(AppUsage(name: name, process: name, system: false, stats: values))
                if prefs.isAI(name) { frame.stats.add(.ai, values.n(.foreground)) }
            }
            tasks(into: &frame, running: activity.running, seconds: interval, enabled: enabled)
        }
        return frame
    }
    private func network(into frame: inout Frame) {
        var buffer = [MDNetwork](repeating: MDNetwork(), count: 128)
        let count = MDInterfaces(&buffer, 128)
        var next = [String: (UInt64, UInt64)]()
        for var link in buffer.prefix(Int(count)) {
            let name = withUnsafeBytes(of: &link.name) {
                String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            if let old = links[name], link.down >= old.0, link.up >= old.1 {
                frame.stats.add(.down, Double(link.down - old.0))
                frame.stats.add(.up, Double(link.up - old.1))
            }
            next[name] = (link.down, link.up)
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
    private func tasks(into frame: inout Frame, running: [Int32: String], seconds: Double, enabled: Set<Section>) {
        var buffer = [MDTask](repeating: MDTask(), count: 8192)
        let count = Int(MDTasks(&buffer, 8192))
        var parents = [Int32: Int32]()
        for task in buffer.prefix(count) { parents[task.pid] = task.parent }
        var next = [Int32: TaskCounter]()
        var newTraffic: [Int32: (Double, Double)]?
        if enabled.contains(.network), frame.date.timeIntervalSince(lastNetwork) >= 30 {
            newTraffic = networkByProcess()
            lastNetwork = frame.date
        }
        for var task in buffer.prefix(count) {
            let pid = task.pid
            let process = withUnsafeBytes(of: &task.name) {
                String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            var ancestor = pid
            for _ in 0..<16 {
                if running[ancestor] != nil { break }
                guard let parent = parents[ancestor], parent > 1, parent != ancestor else { break }
                ancestor = parent
            }
            let name = running[ancestor] ?? process
            var values = Values()
            next[pid] = TaskCounter(birth: task.birth, cpu: task.cpuSeconds, read: task.read, write: task.written)
            if let old = previousTasks[pid], old.birth == task.birth {
                if enabled.contains(.disks) {
                    if task.read >= old.read { values[.read] = Double(task.read - old.read) }
                    if task.written >= old.write { values[.write] = Double(task.written - old.write) }
                }
                if enabled.contains(.performance), seconds > 0 {
                    values[.cpu] = max(0, (task.cpuSeconds - old.cpu) * 100 / seconds)
                }
                if let result = newTraffic?[pid], let before = traffic[pid] {
                    values[.down] = max(0, result.0 - before.0)
                    values[.up] = max(0, result.1 - before.1)
                }
            }
            if enabled.contains(.memory) {
                values[.memory] = Double(task.memory)
                values[.memoryPeak] = Double(task.memory)
            }
            // Keep regular apps and active processes. Skip the idle daemon tail.
            guard
                running[ancestor] != nil || values.n(.read) + values.n(.write) + values.n(.up) + values.n(.down) > 0
                    || values.n(.cpu) >= 0.5 || values.n(.memory) >= 64e6 || pid == 0
            else { continue }
            var app = AppUsage(name: name, process: process, system: running[ancestor] == nil, stats: values)
            if let same = frame.apps[app.id] {
                for key in [Metric.cpu, .memory, .memoryPeak] where app.stats[key] != nil {
                    app.stats.add(key, same.stats.n(key))
                }
                var old = same.stats
                old[.cpu] = nil
                old[.memory] = nil
                old[.memoryPeak] = nil
                app.stats.merge(old)
            }
            frame.apps[app.id] = app
        }
        if let newTraffic { traffic = newTraffic }
        previousTasks = next
    }
}
