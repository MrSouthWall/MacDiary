import Foundation

extension Array {
    // Both the replay index and chart points are in chronological order.
    func nearest(to target: Date, date: (Element) -> Date) -> Int? {
        guard !isEmpty else { return nil }
        var low = 0
        var high = count
        while low < high {
            let middle = low + (high - low) / 2
            if date(self[middle]) < target { low = middle + 1 } else { high = middle }
        }
        if low == 0 { return 0 }
        if low == count { return count - 1 }
        let before = target.timeIntervalSince(date(self[low - 1]))
        return before <= date(self[low]).timeIntervalSince(target) ? low - 1 : low
    }
}

enum Section: Int, CaseIterable {
    case overview, keyboard, mouse, apps, disks, memory, performance, network, battery, events, replay, year, compare,
        settings
    var title: String {
        ["概览", "键盘日记", "鼠标日记", "应用日记", "硬盘日记", "内存日记", "性能日记", "网络日记", "电池日记", "事件日记", "时间回溯", "年度报告", "关联分析", "设置"][
            rawValue]
    }
    var icon: String {
        [
            "square.grid.2x2", "keyboard", "computermouse", "square.stack.3d.up", "externaldrive", "memorychip", "cpu",
            "network", "battery.75", "calendar", "clock.arrow.circlepath", "chart.bar.xaxis", "arrow.left.arrow.right",
            "gearshape",
        ][rawValue]
    }
    static let modules: [Section] = [
        .keyboard, .mouse, .apps, .disks, .memory, .performance, .network, .battery, .events,
    ]
}

enum Period: Int, CaseIterable {
    case today, yesterday, week, month, year, seven, thirty, all, custom
    var title: String {
        ["今天", "昨天", "本周", "本月", "今年", "近 7 天", "近 30 天", "全部", "自定义"][rawValue]
    }
    func interval(at now: Date = Date(), from: Date = Date(), to: Date = Date(), calendar: Calendar = .current)
        -> DateInterval
    {
        let day = calendar.startOfDay(for: now)
        func add(_ d: Int, _ date: Date) -> Date { calendar.date(byAdding: .day, value: d, to: date)! }
        let end = add(1, day)
        switch self {
        case .today: return DateInterval(start: day, end: end)
        case .yesterday: return DateInterval(start: add(-1, day), end: day)
        case .seven, .thirty: return DateInterval(start: add(self == .seven ? -6 : -29, day), end: end)
        case .week, .month, .year:
            let component: Calendar.Component = self == .week ? .weekOfYear : (self == .month ? .month : .year)
            return DateInterval(start: calendar.dateInterval(of: component, for: day)!.start, end: end)
        case .all: return DateInterval(start: Date(timeIntervalSince1970: 0), end: end)
        case .custom:
            return DateInterval(
                start: calendar.startOfDay(for: min(from, to)), end: add(1, calendar.startOfDay(for: max(from, to))))
        }
    }
}

// All bytes use the same SI units. Only deltas can be added. A controller
// counter, a gauge and a sampled average have different aggregation rules.
enum Metric: String, CaseIterable {
    case awake, active, foreground, ai, keys, repeats, shortcuts, clicks, left, right, other, movement, scroll, launches
    case read, write, down, up, swapIn, swapOut, charges, errors, retries
    case cpu, gpu, latency, memory, compressed, swap, pressure, temperature, gpuTemperature, fan, thermal, cpuPeak,
        memoryPeak, swapPeak
    case health, level, cycles, charging, capacity, spare, spareLimit, warning, lifeRead, lifeWrite, hours, unsafe,
        mediaErrors, errorLog, warmMinutes, hotMinutes

    case userCPU, kernelCPU, niceCPU, idleCPU, renderer, tiler
    case gpuAllocated, gpuMemory, gpuDriver, wired, internalBytes, purgeable, freeBytes, fileBacked, swapTotal
    case pageIn, pageOut, compressedIn, compressedOut
    case faults, packetsIn, packetsOut, errorsIn, errorsOut, drops, readOps, writeOps, readErrors, writeErrors, readRetries, writeRetries
    case readTime, writeTime, readDelay, writeDelay
    case iops, readSize, writeSize
    case hostReads, hostWrites, busyMinutes, wear
    case externalPower, voltage, amperage, batteryTemperature, fullCapacity, designCapacity, rawCapacity
    case switches, sampleSpan

    enum Rule { case sum, average, last, maximum }
    var rule: Rule {
        switch self {
        case .userCPU, .kernelCPU, .niceCPU, .idleCPU, .renderer, .tiler, .iops, .readSize, .writeSize: return .average
        case .gpuAllocated, .gpuMemory, .gpuDriver, .wired, .internalBytes, .purgeable, .freeBytes, .fileBacked,
            .swapTotal, .hostReads, .hostWrites, .busyMinutes, .wear, .externalPower, .voltage, .amperage,
            .batteryTemperature, .fullCapacity, .designCapacity, .rawCapacity:
            return .last
        case .cpu, .gpu, .latency: return .average
        case .cpuPeak, .memoryPeak, .swapPeak: return .maximum
        case .memory, .compressed, .swap, .pressure, .temperature, .gpuTemperature, .fan, .thermal, .health, .level,
            .cycles, .charging, .capacity, .spare, .spareLimit, .warning, .lifeRead, .lifeWrite, .hours, .unsafe,
            .mediaErrors, .errorLog, .warmMinutes, .hotMinutes:
            return .last
        default: return .sum
        }
    }

    var title: String {
        switch self {
        case .userCPU: return "用户态CPU"
        case .kernelCPU: return "系统态CPU"
        case .niceCPU: return "低优先级CPU"
        case .idleCPU: return "空闲CPU"
        case .renderer: return "渲染利用率"
        case .tiler: return "分块利用率"
        case .gpuAllocated: return "GPU已分配内存"
        case .gpuMemory: return "GPU在用内存"
        case .gpuDriver: return "GPU驱动内存"
        case .wired: return "固定内存"
        case .internalBytes: return "内部内存"
        case .purgeable: return "可清除内存"
        case .freeBytes: return "空闲内存"
        case .fileBacked: return "文件映射内存"
        case .swapTotal: return "Swap总量"
        case .pageIn: return "页面调入"
        case .pageOut: return "页面调出"
        case .compressedIn: return "压缩量"
        case .compressedOut: return "解压量"
        case .faults: return "缺页次数"
        case .packetsIn: return "接收包"
        case .packetsOut: return "发送包"
        case .errorsIn: return "接收错误"
        case .errorsOut: return "发送错误"
        case .drops: return "接收丢包"
        case .readOps: return "读取次数"
        case .writeOps: return "写入次数"
        case .readErrors: return "读取错误"
        case .writeErrors: return "写入错误"
        case .readRetries: return "读取重试"
        case .writeRetries: return "写入重试"
        case .readTime: return "读取总耗时"
        case .writeTime: return "写入总耗时"
        case .readDelay: return "读取累计延迟"
        case .writeDelay: return "写入累计延迟"
        case .iops: return "每秒操作数"
        case .readSize: return "平均单次读取"
        case .writeSize: return "平均单次写入"
        case .hostReads: return "主机读取命令"
        case .hostWrites: return "主机写入命令"
        case .busyMinutes: return "控制器忙碌分钟"
        case .wear: return "已用寿命百分比"
        case .externalPower: return "外接电源"
        case .voltage: return "电池电压"
        case .amperage: return "电池电流"
        case .batteryTemperature: return "电池温度"
        case .fullCapacity: return "满充容量"
        case .designCapacity: return "设计容量"
        case .rawCapacity: return "当前容量"
        case .switches: return "切入前台次数"
        case .sampleSpan: return "采样间隔"
        case .awake: return "使用时间"
        case .active: return "活跃时间"
        case .foreground: return "前台时间"
        case .ai: return "AI 工具时间"
        case .keys: return "键盘敲击"
        case .repeats: return "长按连发"
        case .shortcuts: return "组合键"
        case .clicks: return "鼠标点击"
        case .left: return "左键"
        case .right: return "右键"
        case .other: return "其他按键"
        case .movement: return "移动距离"
        case .scroll: return "滚动距离"
        case .launches: return "启动次数"
        case .read: return "读取"
        case .write: return "写入"
        case .down: return "下载"
        case .up: return "上传"
        case .swapIn: return "换入"
        case .swapOut: return "换出"
        case .charges: return "开始充电"
        case .errors: return "读写错误"
        case .retries: return "重试次数"
        case .cpu: return "CPU 平均"
        case .gpu: return "GPU 平均"
        case .latency: return "平均服务时间"
        case .memory: return "已用内存"
        case .compressed: return "压缩内存"
        case .swap: return "Swap 占用"
        case .pressure: return "内存压力"
        case .temperature: return "温度"
        case .gpuTemperature: return "GPU 温度"
        case .fan: return "风扇转速"
        case .thermal: return "热状态"
        case .cpuPeak: return "CPU 峰值"
        case .memoryPeak: return "内存峰值"
        case .swapPeak: return "Swap 峰值"
        case .health: return "剩余健康度"
        case .level: return "电量"
        case .cycles: return "循环次数"
        case .charging: return "充电状态"
        case .capacity: return "容量"
        case .spare: return "可用备用空间"
        case .spareLimit: return "备用空间阈值"
        case .warning: return "关键警告"
        case .lifeRead: return "累计读取"
        case .lifeWrite: return "累计写入"
        case .hours: return "通电小时"
        case .unsafe: return "异常断电"
        case .mediaErrors: return "介质错误"
        case .errorLog: return "错误日志"
        case .warmMinutes: return "高温分钟"
        case .hotMinutes: return "过热分钟"
        }
    }

    func format(_ value: Double?) -> String {
        guard let n = value, n.isFinite else { return "—" }
        switch self {
        case .userCPU, .kernelCPU, .niceCPU, .idleCPU, .renderer, .tiler, .wear: return Fmt.number(n) + "%"
        case .gpuAllocated, .gpuMemory, .gpuDriver, .wired, .internalBytes, .purgeable, .freeBytes, .fileBacked, .swapTotal, .pageIn, .pageOut, .compressedIn, .compressedOut: return Fmt.bytes(n)
        case .readTime, .writeTime, .readDelay, .writeDelay: return String(format: "%.2f ms", n)
        case .iops: return Fmt.number(n) + " IOPS"
        case .readSize, .writeSize: return Fmt.bytes(n)
        case .externalPower: return n > 0 ? "已连接" : "未连接"
        case .voltage: return Fmt.number(n) + " mV"
        case .amperage: return Fmt.number(n) + " mA"
        case .batteryTemperature: return Fmt.number(n) + " °C"
        case .fullCapacity, .rawCapacity, .designCapacity: return Fmt.number(n) + " mAh"
        case .awake, .active, .foreground, .ai, .sampleSpan: return Fmt.time(n)
        case .read, .write, .down, .up, .swapIn, .swapOut, .swap, .swapPeak, .memory, .memoryPeak, .compressed,
            .lifeRead, .lifeWrite, .capacity:
            return Fmt.bytes(n)
        case .cpu, .cpuPeak, .gpu, .health, .level, .spare, .spareLimit: return Fmt.number(n) + "%"
        case .temperature, .gpuTemperature: return Fmt.number(n) + " °C"
        case .fan: return Fmt.number(n.rounded()) + " RPM"
        case .latency: return String(format: "%.2f ms", n)
        case .pressure: return n >= 4 ? "严重" : n >= 2 ? "偏高" : "正常"
        case .thermal: return ["正常", "温热", "较高", "严重"][Int(min(3, max(0, n)))]
        case .movement, .scroll: return n >= 1000 ? Fmt.number(n / 1000) + " km" : Fmt.number(n) + " m"
        case .charging: return n == 1 ? "充电中" : "未充电"
        case .warning: return n == 0 ? "无" : Fmt.number(n)
        default: return Fmt.number(n.rounded())
        }
    }
}

enum Fmt {
    static func number(_ n: Double) -> String { n.formatted(.number.precision(.fractionLength(0...1))) }
    static func time(_ seconds: Double) -> String {
        let t = Int(max(0, min(1e12, seconds.rounded())))
        if t < 60 { return "\(t) 秒" }
        if t < 3600 { return "\(t/60) 分 \(t%60) 秒" }
        return "\(t/3600) 小时 \(t/60%60) 分"
    }
    static func bytes(_ n: Double) -> String {
        var value = n
        var i = 0
        while abs(value) >= 1000 && i < 5 {
            i += 1
            value /= 1000
        }
        let unit = ["B", "KB", "MB", "GB", "TB", "PB"][i]
        return value.formatted(.number.precision(.fractionLength(0...2))) + " " + unit
    }
    static func date(_ date: Date, _ pattern: String = "MM/dd HH:mm") -> String {
        let cache = Thread.current.threadDictionary
        let key = "MacDiary.date." + pattern
        let f: DateFormatter
        if let cached = cache[key] as? DateFormatter {
            f = cached
        } else {
            f = DateFormatter()
            f.locale = Locale(identifier: "zh_CN")
            f.timeZone = .autoupdatingCurrent
            f.dateFormat = pattern
            cache[key] = f
        }
        return f.string(from: date)
    }
}

struct Values: Codable, Equatable {
    var fields: [String: Double] = [:]
    subscript(_ key: Metric) -> Double? {
        get { fields[key.rawValue] }
        set { fields[key.rawValue] = newValue }
    }
    func n(_ key: Metric) -> Double { self[key] ?? 0 }
    func text(_ key: Metric) -> String { key.format(self[key]) }
    mutating func add(_ key: Metric, _ value: Double = 1) { fields[key.rawValue, default: 0] += value }
    mutating func merge(_ other: Values) {
        for (name, value) in other.fields {
            guard let key = Metric(rawValue: name) else { continue }
            switch key.rule {
            case .sum: add(key, value)
            case .maximum: self[key] = max(value, n(key))
            case .last: self[key] = value
            case .average:
                let count = "_" + name
                let a = fields[count] ?? (self[key] == nil ? 0 : 1)
                let b = other.fields[count] ?? 1
                guard a + b > 0 else { continue }
                self[key] = (a * n(key) + b * value) / (a + b)
                fields[count] = a + b
            }
        }
    }
}

struct SMARTStatus: Codable {
    var checked: Date
    var succeeded: Date?
    var failure: String?
    var summary: String {
        if let failure {
            let last = succeeded.map { " · 上次成功 " + Fmt.date($0, "MM/dd HH:mm:ss") } ?? ""
            return failure + last
        }
        return "更新于 " + Fmt.date(checked, "MM/dd HH:mm:ss")
    }
}

struct Drive: Codable {
    var id: String
    var name: String
    var bsd: String
    var link: String
    var firmware: String
    var smart: SMARTStatus?
    var stats = Values()
}

struct AppUsage: Codable {
    var name: String
    var process: String
    var system: Bool
    var stats = Values()
    var id: String { name + "\t" + process }
}

struct DiaryEvent: Codable {
    var title: String
    var detail: String
    var warning: Bool
    // Archive v1 dates are whole-second ISO strings. Preserve event order
    // across a round trip without breaking readers of the original format.
    var archiveSubsecond: Double?
    init(_ title: String, _ detail: String = "", warning: Bool = false) {
        self.title = title
        self.detail = detail
        self.warning = warning
    }
}

// Optional so old databases and JSON archives decode without a migration.
struct Telemetry: Codable {
    var interfaces: [String: Values] = [:]
    var sensors: [String: Double]?
    var thermalAt: Date?
    var trafficAt: Date?
    var trafficFailed: Bool?

    mutating func merge(_ next: Telemetry) {
        for (name, stats) in next.interfaces { interfaces[name, default: Values()].merge(stats) }
        if next.thermalAt != nil {
            sensors = next.sensors
            thermalAt = next.thermalAt
        }
        if next.trafficAt != nil {
            trafficAt = next.trafficAt
            trafficFailed = next.trafficFailed
        }
    }
}

struct Frame: Codable {
    enum Origin: String, Codable { case live, hour, systemStats, powerLog, event }
    var id = UUID().uuidString
    var machine: String
    var date: Date
    var origin: Origin = .live
    var stats = Values()
    var drives: [String: Drive] = [:]
    var apps: [String: AppUsage] = [:]
    var keys: [String: Int] = [:]
    var keyboardByApp: [String: KeyboardSummary]?
    var event: DiaryEvent?
    var telemetry: Telemetry?
    // Resolve concurrent helper processes before combining samples over time.
    var rolledApps: [String: AppUsage]?
    var loadByForegroundApp: [String: Values]?

    // A new helper may have no CPU delta yet. It must never erase a
    // simultaneous sibling's reading, whichever PID was enumerated first.
    mutating func includeConcurrent(_ app: AppUsage) {
        let id = app.id
        guard var existing = apps[id] else { apps[id] = app; return }
        var extra = app.stats
        for key in [Metric.cpu, .memory, .memoryPeak] {
            if let contribution = extra[key] {
                existing.stats.add(key, contribution)
                extra[key] = nil
            }
        }
        existing.stats.merge(extra)
        existing.system = existing.system && app.system
        apps[id] = existing
    }

    mutating func include(_ app: AppUsage) {
        let id = app.id
        if apps[id] == nil { apps[id] = app } else { apps[id]?.stats.merge(app.stats) }
    }
    mutating func merge(_ next: Frame) {
        if !next.apps.isEmpty || next.rolledApps != nil {
            if rolledApps == nil { rolledApps = [:] }
            if loadByForegroundApp == nil { loadByForegroundApp = [:] }
            for (name, app) in next.groups {
                if rolledApps?[name] == nil {
                    rolledApps?[name] = app
                } else {
                    rolledApps?[name]?.stats.merge(app.stats)
                }
                guard app.stats.n(.foreground) > 0 else { continue }
                var load = Values()
                if let previous = next.loadByForegroundApp?[name] {
                    load = previous
                } else {
                    load[.memoryPeak] = next.stats[.memoryPeak]
                    load[.write] = next.stats[.write]
                    load[.swapOut] = next.stats[.swapOut]
                    if let pressure = next.stats[.pressure] {
                        load[.active] = pressure >= 2 ? app.stats.n(.foreground) : 0
                    }
                }
                loadByForegroundApp?[name, default: Values()].merge(load)
            }
        }
        stats.merge(next.stats)
        if let extra = next.telemetry {
            if telemetry == nil { telemetry = extra } else { telemetry?.merge(extra) }
        }
        for (id, var drive) in next.drives {
            if var previous = drives[id]?.stats {
                previous.merge(drive.stats)
                drive.stats = previous
            }
            drives[id] = drive
        }
        for app in next.apps.values { include(app) }
        if let breakdown = next.keyboardByApp {
            if keyboardByApp == nil { keyboardByApp = [:] }
            for (name, input) in breakdown { keyboardByApp?[name, default: KeyboardSummary()].merge(input) }
        }
        for (key, value) in next.keys { keys[key, default: 0] += value }
    }
    var groups: [String: AppUsage] {
        if let rolledApps { return rolledApps }
        var result = [String: AppUsage](minimumCapacity: apps.count)
        for var row in apps.values {
            guard var group = result[row.name] else {
                row.process = ""
                result[row.name] = row
                continue
            }
            for key in [Metric.cpu, .memory, .memoryPeak] where row.stats[key] != nil {
                group.stats.add(key, row.stats.n(key))
                row.stats[key] = nil
            }
            group.stats.merge(row.stats)
            group.system = group.system && row.system
            result[row.name] = group
        }
        return result
    }
    static func total(_ frames: [Frame]) -> Frame {
        var total = Frame(machine: "", date: frames.last?.date ?? Date())
        for f in frames { total.merge(f) }
        return total
    }

    // The overview and annual leaderboard only need foreground time and
    // writes. Keep writes on days when the app was entirely in the background.
    func summary() -> Frame {
        var row = self
        row.apps = [:]
        row.loadByForegroundApp = nil
        row.rolledApps = groups.compactMapValues { app in
            guard app.stats.n(.foreground) > 0 || app.stats.n(.write) > 0 else { return nil }
            var item = app
            item.stats = Values()
            item.stats[.foreground] = app.stats[.foreground]
            item.stats[.write] = app.stats[.write]
            return item
        }
        return row
    }
}

struct Report {
    var rows: [Frame]
    var total: Frame
    var days: [Date: Frame]
    var events: [Frame]
    var groups: [String: AppUsage]
    // A sample's process list contributes once to the total. The charts
    // retain the much smaller fields they use instead of every process.
    mutating func appendSample(_ sample: Frame, section: Section, calendar: Calendar) {
        var row = sample
        if row.rolledApps == nil && !row.apps.isEmpty { row.rolledApps = row.groups }
        if section != .apps { row.apps = [:] }
        total.merge(row)
        total.date = row.date
        row.apps = [:]
        row.loadByForegroundApp = nil
        if section != .apps && section != .compare { row.rolledApps = nil }
        rows.append(row)
        let date = calendar.startOfDay(for: row.date)
        if section != .compare { row.rolledApps = nil }
        days[date, default: Frame(machine: "", date: date)].merge(row)
    }
    // Daily input is already bucketed. Retain per-day app data only for the
    // two pages that drill into it. Process details are needed just in total.
    mutating func appendDay(_ day: Frame, section: Section) {
        var row = day
        if section != .apps { row.apps = [:] }
        total.merge(row)
        total.date = row.date
        row.apps = [:]
        row.loadByForegroundApp = nil
        if section != .apps && section != .compare { row.rolledApps = nil }
        days[row.date] = row
        rows.append(row)
    }
    init(_ rows: [Frame], timeline: Bool = false) {
        self.rows = rows
        if timeline {
            total = Frame(machine: "", date: Date())
            days = [:]
            events = []
            groups = [:]
            return
        }
        total = Frame.total(rows)
        days = Self.buckets(rows, by: .day)
        events = rows.reversed().filter { $0.event != nil }
        groups = total.groups
    }
    static func buckets(_ frames: [Frame], by component: Calendar.Component) -> [Date: Frame] {
        var result = [Date: Frame]()
        let calendar = Calendar.current
        for frame in frames where frame.event == nil {
            guard let date = calendar.dateInterval(of: component, for: frame.date)?.start else { continue }
            result[date, default: Frame(machine: "", date: date)].merge(frame)
        }
        return result
    }
}

struct Budget: Codable {
    var daily = 0.0
    var weekly = 0.0
    var monthly = 0.0
}

enum SamplingLevel: String, CaseIterable {
    case low, standard, high

    var title: String {
        switch self {
        case .low: return "低"
        case .standard: return "标准"
        case .high: return "高"
        }
    }

    struct Intervals {
        let sample, traffic, thermal, smart, diskInfo, batteryHealth: TimeInterval
        var tolerance: TimeInterval { min(5, sample * 0.1) }
        var sampleTime: String { time(sample) }
        var samplesPerHour: Int { Int(3600 / sample) }

        private func time(_ value: TimeInterval) -> String {
            value < 60 ? "\(Int(value)) 秒" : "\(Int(value / 60)) 分钟"
        }
        var description: String {
            return "系统与应用资源每 \(sampleTime)，应用流量每 \(time(traffic))，温度与风扇每 \(time(thermal))。"
                + "硬盘健康每 \(time(smart))，硬盘信息每 \(time(diskInfo))，电池健康每 \(time(batteryHealth))。"
        }
    }

    // All probes run on the same timer. Slower periods are multiples of
    // the base interval so they do not introduce additional wakeups.
    var intervals: Intervals {
        switch self {
        case .low:
            return Intervals(sample: 300, traffic: 600, thermal: 600, smart: 900, diskInfo: 1800, batteryHealth: 3600)
        case .standard:
            return Intervals(sample: 60, traffic: 120, thermal: 120, smart: 300, diskInfo: 600, batteryHealth: 1800)
        case .high:
            return Intervals(sample: 15, traffic: 60, thermal: 30, smart: 120, diskInfo: 240, batteryHealth: 900)
        }
    }

    init(defaults: UserDefaults) {
        if let raw = defaults.string(forKey: "samplingLevel") {
            self = SamplingLevel(rawValue: raw) ?? .standard
        } else {
            switch defaults.double(forKey: "interval") {
            case 15, 30: self = .high
            case 300: self = .low
            default: self = .standard
            }
        }
    }
}

enum StatusIcon: String, CaseIterable {
    case gear = "gearshape.fill" // Keep the stored preference from earlier versions.
    case vinyl, radar, yinYang, orbit

    var title: String {
        switch self {
        case .gear: return "齿轮"
        case .vinyl: return "黑胶唱片"
        case .radar: return "雷达扫描"
        case .yinYang: return "太极"
        case .orbit: return "卫星轨道"
        }
    }
}

enum StatusMetric: String, CaseIterable {
    case network, cpu, memory, storage, icon

    var title: String {
        switch self {
        case .network: return "网速"
        case .cpu: return "CPU 使用率"
        case .memory: return "已用内存"
        case .storage: return "启动盘可用空间"
        case .icon: return "仅显示图标"
        }
    }

    var module: Section? {
        switch self {
        case .network: return .network
        case .cpu: return .performance
        case .memory: return .memory
        case .storage: return .disks
        case .icon: return nil
        }
    }

    func available(in enabled: Set<Section>) -> Bool {
        module.map(enabled.contains) ?? true
    }

    func title(in enabled: Set<Section>) -> String {
        guard let module, !enabled.contains(module) else { return title }
        return title + "（\(module.title)已关闭）"
    }
}

struct Preferences {
    let defaults: UserDefaults
    var enabled: Set<Section>
    var budgets: [String: Budget]
    var aiNames: [String]
    var notifications: Bool
    var samplingLevel: SamplingLevel
    var statusMetric: StatusMetric
    var statusIcon: StatusIcon
    init(_ defaults: UserDefaults = .standard) {
        self.defaults = defaults
        enabled = Set(
            Section.modules.filter {
                let key = "record.\($0.rawValue)"
                return defaults.object(forKey: key) == nil ? $0 != .keyboard : defaults.bool(forKey: key)
            })
        budgets =
            defaults.data(forKey: "budgets").flatMap { try? JSONDecoder().decode([String: Budget].self, from: $0) }
            ?? [:]
        aiNames = (defaults.string(forKey: "ai") ?? "Codex,ChatGPT,Claude,Cursor,Antigravity,Copilot,DeepSeek,Gemini")
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        notifications = defaults.bool(forKey: "notifications")
        samplingLevel = SamplingLevel(defaults: defaults)
        statusMetric = defaults.string(forKey: "statusMetric").flatMap(StatusMetric.init(rawValue:)) ?? .network
        statusIcon = defaults.string(forKey: "statusIcon").flatMap(StatusIcon.init(rawValue:)) ?? .orbit
    }
    func isAI(_ app: String) -> Bool { aiNames.contains { app.localizedCaseInsensitiveContains($0) } }
    func save() {
        for module in Section.modules { defaults.set(enabled.contains(module), forKey: "record.\(module.rawValue)") }
        defaults.set(try? JSONEncoder().encode(budgets), forKey: "budgets")
        defaults.set(aiNames.joined(separator: ","), forKey: "ai")
        defaults.set(notifications, forKey: "notifications")
        defaults.set(samplingLevel.rawValue, forKey: "samplingLevel")
        defaults.set(statusMetric.rawValue, forKey: "statusMetric")
        defaults.set(statusIcon.rawValue, forKey: "statusIcon")
    }
    static func identity(_ defaults: UserDefaults = .standard) -> String {
        if let id = defaults.string(forKey: "device") { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: "device")
        return id
    }
}
