import Foundation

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

    enum Rule { case sum, average, last, maximum }
    var rule: Rule {
        switch self {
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
        case .awake, .active, .foreground, .ai: return Fmt.time(n)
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
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = pattern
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
                self[key] = (a * n(key) + b * value) / max(1, a + b)
                fields[count] = a + b
            }
        }
    }
}

struct Drive: Codable {
    var id: String
    var name: String
    var bsd: String
    var link: String
    var firmware: String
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
    init(_ title: String, _ detail: String = "", warning: Bool = false) {
        self.title = title
        self.detail = detail
        self.warning = warning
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
    var event: DiaryEvent?
    // Resolve concurrent helper processes before combining samples over time.
    var rolledApps: [String: AppUsage]?
    var loadByForegroundApp: [String: Values]?

    mutating func include(_ app: AppUsage) {
        if apps[app.id] == nil { apps[app.id] = app } else { apps[app.id]?.stats.merge(app.stats) }
    }
    mutating func merge(_ next: Frame) {
        if !next.apps.isEmpty {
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
        for (id, var drive) in next.drives {
            if var previous = drives[id]?.stats {
                previous.merge(drive.stats)
                drive.stats = previous
            }
            drives[id] = drive
        }
        for app in next.apps.values { include(app) }
        for (key, value) in next.keys { keys[key, default: 0] += value }
    }
    var groups: [String: AppUsage] {
        if let rolledApps { return rolledApps }
        var result = [String: AppUsage]()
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
}

struct Report {
    var rows: [Frame]
    var total: Frame
    var days: [Date: Frame]
    var events: [Frame]
    var groups: [String: AppUsage]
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

struct Preferences {
    let defaults: UserDefaults
    var enabled: Set<Section>
    var budgets: [String: Budget]
    var aiNames: [String]
    var notifications: Bool
    var interval: Double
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
        interval = defaults.double(forKey: "interval")
        if ![15, 30, 60, 300].contains(interval) { interval = 60 }
    }
    func isAI(_ app: String) -> Bool { aiNames.contains { app.localizedCaseInsensitiveContains($0) } }
    func save() {
        for module in Section.modules { defaults.set(enabled.contains(module), forKey: "record.\(module.rawValue)") }
        defaults.set(try? JSONEncoder().encode(budgets), forKey: "budgets")
        defaults.set(aiNames.joined(separator: ","), forKey: "ai")
        defaults.set(notifications, forKey: "notifications")
        defaults.set(interval, forKey: "interval")
    }
    static func identity(_ defaults: UserDefaults = .standard) -> String {
        if let id = defaults.string(forKey: "device") { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: "device")
        return id
    }
}
