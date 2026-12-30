import Foundation

extension Checks {
    // Simulate one year after normal retention, with the most recent hour still open.
    // Use the same device, payload shape and amount of detail in each measurement.
    static func makeYear(_ store: DiaryStore, start: Date) throws {
        try store.register("local", name: "Performance test")
        var minute = sample(start)
        for i in 0..<300 {
            var app = AppUsage(name: "Application-\(i / 2)", process: "Process-\(i)", system: i % 3 == 0)
            let value = Double((i + 1) * 7919 % 123457)
            app.stats[.cpu] = value / 92312
            app.stats[.memory] = value * 16384
            app.stats[.memoryPeak] = value * 16384
            app.stats[.read] = i % 5 == 0 ? value * 4096 : 0
            app.stats[.write] = i % 3 == 0 ? value * 512 : 0
            minute.include(app)
        }
        var hourly = Frame.total(Array(repeating: minute, count: 60))
        hourly.machine = "local"
        hourly.origin = .hour
        for day in 0..<365 {
            let date = cal.date(byAdding: .day, value: day, to: start)!
            let morning = cal.date(bySettingHour: 8, minute: 0, second: 0, of: date)!
            var rows = [Frame]()
            for i in 0..<5 {
                rows.append(
                    Frame(
                        machine: "local", date: morning.addingTimeInterval(Double(i * 3600)),
                        origin: .event, event: DiaryEvent("Test")))
            }
            if day < 335 {
                for hour in 0..<12 {
                    hourly.id = "hour-\(day)-\(hour)"
                    hourly.date = morning.addingTimeInterval(Double(hour * 3600))
                    rows.append(hourly)
                }
            } else {
                for i in 0..<720 {
                    minute.id = UUID().uuidString
                    minute.date = morning.addingTimeInterval(Double(i * 60))
                    rows.append(minute)
                }
            }
            try store.save(rows)
            if day >= 335 {
                for h in 0...(day == 364 ? 11 : 12) {
                    try store.cacheCompletedHour(at: morning.addingTimeInterval(Double(h * 3600)), machine: "local")
                }
            }

        }
    }

    static func measured<T>(_ label: String, _ body: () throws -> T) rethrows -> T {
        let start = ProcessInfo.processInfo.systemUptime
        let result = try body()
        let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
        print("\(label) \(String(format: "%.1f", elapsed)) ms")
        return result
    }

    static func performance() throws {
        let start = cal.date(from: DateComponents(year: 2025, month: 1, day: 1))!
        let year = cal.dateInterval(of: .year, for: start)!
        let store = try DiaryStore(folder: temp.appendingPathComponent("year"))
        try measured("Seed year") { try makeYear(store, start: start) }
        let original = try measured("Full hourly scan") {
            Report(try store.load(year, machine: "local", compact: true, useHours: true))
        }
        // Discard publications from this reader so the next measurement
        // still starts without daily or monthly caches.
        let uncached = try measured("Annual app list without daily or monthly cache") {
            try DiaryStore(reading: store.url).snapshot {
                try $0.applicationReport(year, machine: "local", selected: nil)
            }
        }
        precondition(uncached.days.count == 365 && uncached.groups.count == original.groups.count)
        for (name, app) in original.groups {
            let group = uncached.groups[name]!
            for metric in Metric.allCases {
                let expected = app.stats.n(metric)
                precondition(abs(group.stats.n(metric) - expected) < max(1, abs(expected)) * 1e-9)
            }
        }
        let cold = try measured("Build daily cache") {
            try store.report(year, machine: "local", section: .year)
        }
        precondition(original.days.count == 365 && original.total.stats.n(.awake) == 365 * 12 * 3600)
        precondition(cold.total.stats.n(.awake) == original.total.stats.n(.awake))
        let list = try measured("Build annual app list from daily totals") {
            try store.applicationReport(year, machine: "local", selected: nil)
        }
        precondition(list.total.apps.isEmpty && list.groups.count == 153)
        try measured("Prepare 12 monthly detail indexes") {
            for month in 0..<12 {
                let date = cal.date(byAdding: .month, value: month, to: start)!
                try store.prepareAppMonth(cal.dateInterval(of: .month, for: date)!, machine: "local")
            }
        }
        // A new connection ensures that persisted summaries work after reopening.
        let reader = try DiaryStore(reading: store.url)
        let partial = DateInterval(start: start, end: year.end.addingTimeInterval(-3 * 3600))
        let running = try measured("Annual app list with open month and 60 uncached minutes") {
            try reader.snapshot { try $0.applicationReport(partial, machine: "local", selected: nil) }
        }
        precondition(running.groups["Codex"]?.stats.n(.foreground) == 365 * 720 * 32)
        for selected: String? in [nil, "Application-42"] {
            let result = try measured(selected == nil ? "Annual app list" : "Annual app detail") {
                try reader.snapshot { try $0.applicationReport(year, machine: "local", selected: selected) }
            }
            precondition(result.days.count == 365 && result.groups.count == 153)
            precondition(result.total.apps.count == (selected == nil ? 0 : 2))
            precondition(result.groups["Codex"]?.stats.n(.foreground) == 365 * 720 * 32)
            if let selected {
                precondition(result.rows.allSatisfy { $0.groups.count == 1 && $0.groups[selected] != nil })
                for (key, app) in result.total.apps {
                    precondition(original.total.apps[key]?.stats[.write] == app.stats[.write])
                }
            }
        }
        for section in [Section.year, .overview, .apps, .compare, .events, .replay] {
            try autoreleasepool {
                let report = try measured(section == .apps ? "All process details (reference)" : "Cached \(section)") {
                    try reader.snapshot { try $0.report(year, machine: "local", section: section) }
                }
                switch section {
                case .events: precondition(report.events.count == 365 * 5)
                case .replay: precondition(report.rows.count == 335 * 12 + 30 * 720)
                default:
                    precondition(report.days.count == 365 && report.total.stats.n(.awake) == 365 * 12 * 3600)
                    precondition(report.groups["Codex"]?.stats.n(.foreground) == 365 * 720 * 32)
                    precondition(
                        report.groups["Application-0"]?.stats[.write] == original.groups["Application-0"]?.stats[.write]
                    )
                    precondition(report.rows.allSatisfy { $0.apps.isEmpty })
                }
            }
        }
    }
}
