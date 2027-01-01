import Foundation

/// Optional, unordered counts. Older archives have no application breakdown.
struct KeyboardSummary: Codable, Equatable {
    var keys = [String: Int]()
    var left = 0
    var right = 0
    var shortcuts = 0
    var repeats = 0

    var isValid: Bool {
        keys.values.allSatisfy { (0...1_000_000_000).contains($0) }
            && [left, right, shortcuts, repeats].allSatisfy { (0...1_000_000_000).contains($0) }
    }

    mutating func merge(_ other: Self) {
        for (code, count) in other.keys { keys[code, default: 0] += count }
        left += other.left
        right += other.right
        shortcuts += other.shortcuts
        repeats += other.repeats
    }
}

extension Frame {
    func keyboardSummary(for names: Set<String>) -> KeyboardSummary {
        if names.isEmpty {
            func count(_ metric: Metric) -> Int { Int(min(1e15, max(0, stats.n(metric)))) }
            return KeyboardSummary(keys: keys, left: count(.left), right: count(.right),
                                   shortcuts: count(.shortcuts), repeats: count(.repeats))
        }
        return names.reduce(into: KeyboardSummary()) { result, name in
            if let summary = keyboardByApp?[name] { result.merge(summary) }
        }
    }
}

enum KeyboardStatisticsSource: String, CaseIterable {
    case combined = "全部来源"
    case diary = "日记汇总"
    case history = "回放记录"
}

extension KeyboardSummary {
    func keyboardFrame(at date: Date, apps: [String: KeyboardSummary]) -> Frame {
        var stats = Values()
        stats[.keys] = Double(keys.values.reduce(0, +))
        stats[.left] = Double(left)
        stats[.right] = Double(right)
        return Frame(machine: "", date: date, origin: .hour, stats: stats, keys: keys, keyboardByApp: apps)
    }

    // Summary records intentionally lack event IDs. Match counts only within
    // one local hour and one app, then account for unclassified diary samples.
    mutating func includeMaximum(_ other: KeyboardSummary) {
        for (code, count) in other.keys { keys[code] = max(keys[code] ?? 0, count) }
        left = max(left, other.left)
        right = max(right, other.right)
    }
}

extension Frame {
    var hasKeyboardActivity: Bool {
        !keys.isEmpty || stats.n(.keys) > 0 || stats.n(.left) > 0 || stats.n(.right) > 0
    }

    mutating func includeReplayHour(_ replay: Frame) {
        var apps = keyboardByApp ?? [:]
        for (name, input) in replay.keyboardByApp ?? [:] {
            apps[name, default: KeyboardSummary()].includeMaximum(input)
        }
        var total = keyboardSummary(for: [])
        total.includeMaximum(replay.keyboardSummary(for: []))
        total.includeMaximum(apps.values.reduce(into: KeyboardSummary()) { $0.merge($1) })
        keyboardByApp = apps
        keys = total.keys
        stats[.keys] = max(stats.n(.keys), Double(keys.values.reduce(0, +)))
        stats[.left] = Double(total.left)
        stats[.right] = Double(total.right)
    }
}
