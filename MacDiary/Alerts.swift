import Foundation

struct Alerts {
    private var last: Frame?
    private var thunderbolt: Set<String>?
    private var notified = [String: Date]()
    private var budgets = [String: Double]()
    private var calendar = Calendar.current

    mutating func seed(_ frames: [Frame]) {
        budgets.removeAll()
        for frame in frames { _ = spending(frame, limits: [:]) }
        last = frames.last(where: { $0.origin == .live })
    }
    mutating func resetConnections() {
        thunderbolt = nil
        last = nil
    }

    private mutating func spending(_ frame: Frame, limits: [String: Budget]) -> [DiaryEvent] {
        var events = [DiaryEvent]()
        for drive in frame.drives.values {
            let limit = limits[drive.id] ?? Budget()
            let periods: [(Calendar.Component, String, Double)] = [
                (.day, "日", limit.daily), (.weekOfYear, "周", limit.weekly), (.month, "月", limit.monthly),
            ]
            for (component, text, threshold) in periods {
                let start = calendar.dateInterval(of: component, for: frame.date)!.start
                let key = drive.id + text + String(start.timeIntervalSince1970)
                let old = budgets[key, default: 0]
                let sum = old + drive.stats.n(.write)
                budgets[key] = sum
                if threshold > 0 && old < threshold * 1e9 && sum >= threshold * 1e9 {
                    events.append(DiaryEvent("超过\(text)写入预算", drive.name + " · " + Fmt.bytes(sum), warning: true))
                }
            }
        }
        return events
    }

    mutating func evaluate(_ frame: Frame, devices: Set<String>, prefs: Preferences, trackConnections: Bool = true)
        -> [DiaryEvent]
    {
        defer {
            last = frame
            thunderbolt = devices
        }
        guard prefs.enabled.contains(.events) else { return [] }
        var result = spending(frame, limits: prefs.budgets)
        let stats = frame.stats
        let duration = stats.n(.awake)
        if trackConnections, let previous = thunderbolt {
            for name in previous.subtracting(devices) { result.append(DiaryEvent("雷雳设备断开", name, warning: true)) }
            for name in devices.subtracting(previous) { result.append(DiaryEvent("雷雳设备已连接", name)) }
        }
        if let old = last {
            for (id, drive) in old.drives where trackConnections && frame.drives[id] == nil {
                result.append(DiaryEvent("硬盘连接中断", drive.name + " · 也可能已正常推出", warning: true))
            }
            for (id, drive) in frame.drives where trackConnections && old.drives[id] == nil {
                result.append(DiaryEvent("硬盘已连接", drive.name))
            }
            if stats.n(.pressure) >= 2 && old.stats.n(.pressure) < stats.n(.pressure) {
                result.append(DiaryEvent("内存压力升高", stats.text(.pressure), warning: true))
            }
            if stats.n(.thermal) >= 2 && old.stats.n(.thermal) < stats.n(.thermal) {
                result.append(DiaryEvent("系统热状态变化", stats.text(.thermal), warning: true))
            }
        }
        for (id, drive) in frame.drives {
            let v = drive.stats
            let old = last?.drives[id]?.stats ?? Values()
            func warn(_ title: String, _ detail: String) {
                result.append(DiaryEvent(title, drive.name + " · " + detail, warning: true))
            }
            if v.n(.temperature) >= 70 && old.n(.temperature) < 70 { warn("硬盘温度偏高", v.text(.temperature)) }
            if v.n(.warning) > 0 && v[.warning] != old[.warning] { warn("SMART 警告", v.text(.warning)) }
            if v.n(.latency) > 100 && old.n(.latency) <= 100 { warn("硬盘响应变慢", v.text(.latency)) }
            if v.n(.errors) + v.n(.retries) > 0 { warn("磁盘读写异常", "错误 \(v.text(.errors)) · 重试 \(v.text(.retries))") }
            if let a = old[.health], let b = v[.health], b < a {
                warn("硬盘剩余寿命下降", old.text(.health) + " → " + v.text(.health))
            }
            for key in [Metric.unsafe, .mediaErrors, .errorLog] {
                if let a = old[key], let b = v[key], b > a {
                    warn(key.title + "增加", old.text(key) + " → " + v.text(key))
                }
            }
        }
        if duration > 0 {
            if stats.n(.swapOut) / duration > 1e9 / 60 {
                result.append(DiaryEvent("频繁换出内存", Fmt.time(duration) + "内换出 " + stats.text(.swapOut), warning: true))
            }
            for group in frame.groups.values where group.stats.n(.write) > max(1e9, duration * 5e9 / 60) {
                result.append(
                    DiaryEvent(
                        "应用写入突增", group.name + " · " + Fmt.time(duration) + "内写入 " + group.stats.text(.write),
                        warning: true))
            }
        }
        var filtered = [DiaryEvent]()
        for event in result {
            let id = event.title + (event.detail.components(separatedBy: " · ").first ?? "")
            if ["频繁换出内存", "应用写入突增", "磁盘读写异常"].contains(event.title) {
                let key = event.title == "频繁换出内存" ? event.title : id
                if let time = notified[key], frame.date.timeIntervalSince(time) < 900 { continue }
                notified[key] = frame.date
            }
            filtered.append(event)
        }
        return filtered
    }
}
