import Foundation

extension Checks {
    static func reportChecks() throws {
        let suite = "Sampling-" + UUID().uuidString
        let settings = UserDefaults(suiteName: suite)!
        defer { settings.removePersistentDomain(forName: suite) }
        precondition(Preferences(settings).samplingLevel == .standard)
        for (seconds, expected) in [
            (15, SamplingLevel.high), (30, .high), (60, .standard), (300, .low), (0, .standard),
        ] {
            settings.set(seconds, forKey: "interval")
            precondition(Preferences(settings).samplingLevel == expected)
        }
        var configuration = Preferences(settings)
        for level in SamplingLevel.allCases {
            configuration.samplingLevel = level
            configuration.save()
            precondition(Preferences(settings).samplingLevel == level)
            let cadence = level.intervals
            for seconds in [cadence.traffic, cadence.thermal, cadence.smart, cadence.diskInfo, cadence.batteryHealth] {
                precondition(seconds >= cadence.sample && seconds.truncatingRemainder(dividingBy: cadence.sample) == 0)
            }
            precondition(cadence.diskInfo.truncatingRemainder(dividingBy: cadence.smart) == 0)
        }
        precondition(SamplingLevel.allCases.map { $0.intervals.sample } == [300, 60, 15])
        precondition(SamplingLevel.allCases.map { $0.intervals.traffic } == [600, 120, 60])
        precondition(ProbeSchedule.interval(600, away: true, lowPower: true, thermal: .critical) == 600)
        try appMonthChecks()
        var schedule = ProbeSchedule()
        let interval = ProbeSchedule.interval(120, away: false, lowPower: false, thermal: .nominal)
        precondition(interval == 120)
        precondition(ProbeSchedule.interval(120, away: true, lowPower: false, thermal: .nominal) == 300)
        precondition(ProbeSchedule.interval(120, away: false, lowPower: true, thermal: .nominal) == 300)
        precondition(ProbeSchedule.interval(120, away: false, lowPower: false, thermal: .serious) == 300)
        var probes = 0
        for offset in stride(from: 0, to: 3600, by: 15) {
            if schedule.due(at: now.addingTimeInterval(Double(offset)), every: interval) { probes += 1 }
        }
        precondition(probes == 30 && schedule.due(at: now, every: interval))
        precondition(!schedule.due(at: now.addingTimeInterval(114), every: interval, tolerance: 5))
        precondition(schedule.due(at: now.addingTimeInterval(119), every: interval, tolerance: 5))

        let store = try DiaryStore(folder: temp.appendingPathComponent("reports"))
        let start = cal.date(byAdding: .day, value: -48, to: cal.startOfDay(for: now))!
        let range = DateInterval(start: start, end: now)
        var rows: [Frame] = []
        for i in 0..<6 {
            var row = sample(start.addingTimeInterval(Double([60, 120, 180, 3750, 86400, 87000][i])), n: i)
            var helper = AppUsage(name: "Codex", process: "Helper", system: false)
            helper.stats[.write] = 120
            helper.stats[.cpu] = 13
            row.include(helper)
            rows.append(row)
        }
        let expected = Report(rows)
        try store.save(rows)
        let latestDay = try store.missingPeriod(.day, before: cal.startOfDay(for: now), machine: "local")
        precondition(latestDay?.start == cal.startOfDay(for: rows.last!.date))
        precondition(rows.nearest(to: start.addingTimeInterval(179)) { $0.date } == 2)
        try store.cacheCompletedHour(at: start.addingTimeInterval(3600), machine: "local")
        try store.cacheCompletedHour(at: start.addingTimeInterval(7200), machine: "local")
        let events = rows.map { Frame(machine: "local", date: $0.date, origin: .event, event: DiaryEvent("Event")) }
        try store.save(events)

        func check(_ report: Report, section: Section) {
            precondition(report.days.count == 2 && report.rows.count == 2)
            precondition(report.total.stats.n(.awake) == 360 && report.total.keys == expected.total.keys)
            precondition(report.total.drives["test"]?.stats == expected.total.drives["test"]?.stats)
            precondition(abs(report.total.stats.n(.cpu) - expected.total.stats.n(.cpu)) < 1e-9)
            precondition(report.total.stats[.memory] == expected.total.stats[.memory])
            precondition(report.groups["Codex"]?.stats[.write] == expected.groups["Codex"]?.stats[.write])
            if section == .apps {
                precondition(report.total.apps["Codex\tHelper"]?.stats.n(.write) == 720)
                precondition(report.rows.first?.groups["Codex"]?.stats[.foreground] == 128)
            }
            if section == .compare {
                precondition(report.total.loadByForegroundApp?["Codex"]?[.write] == expected.total.stats[.write])
            }
            if section == .overview { precondition(report.events.map(\.id) == events.suffix(4).reversed().map(\.id)) }
        }
        for section in [Section.overview, .year, .apps, .compare, .disks, .keyboard] {
            check(try store.report(range, machine: "local", section: section), section: section)
        }
        let remaining = try store.missingPeriod(.day, before: cal.startOfDay(for: now), machine: "local")
        precondition(remaining == nil)
        let history = try store.report(range, machine: "local", section: .events)
        precondition(history.events.map(\.id) == events.reversed().map(\.id))
        let timeline = try store.report(range, machine: "local", section: .replay)
        precondition(timeline.rows.count == rows.count)
        let boundary = DateInterval(start: rows[1].date, end: rows[3].date)
        let partial = try store.report(boundary, machine: nil, section: .year)
        precondition(partial.total.stats[.awake] == 120)
        let other = sample(rows[2].date, machine: "second")
        _ = try store.merge(Archive(computers: ["second": "B"], records: [other]), excluding: "local")
        let both = try store.report(range, machine: nil, section: .year)
        precondition(both.total.stats[.awake] == 420)
        let late = sample(start.addingTimeInterval(90))
        try store.save([late])
        let changed = try store.report(range, machine: "local", section: .year)
        let changedAll = try store.report(range, machine: nil, section: .year)
        precondition(changed.total.stats[.awake] == 420 && changedAll.total.stats[.awake] == 480)
        try store.remove(DateInterval(start: late.date, duration: 1), machine: "local")
        check(try store.report(range, machine: "local", section: .year), section: .year)
        try store.rollUp(machine: "local", before: now)
        check(try store.report(range, machine: "local", section: .apps), section: .apps)
        let rolled = try store.load(range, machine: "local")
        precondition(rolled.filter { $0.origin == .hour }.count == 3 && rolled.filter { $0.event != nil }.count == 6)
        try store.remove(range, machine: "local")
        let cleared = try store.report(range, machine: nil, section: .overview)
        precondition(cleared.total.stats[.awake] == 60 && cleared.events.isEmpty)

        // The first closed hour is maintained incrementally, the second
        // starts before a simulated restart and must recover its missing row.
        let folder = temp.appendingPathComponent("incremental")
        let h = cal.dateInterval(of: .hour, for: now)!.start
        let hours = DateInterval(start: h, duration: 7200)
        let firstHour = DateInterval(start: h, duration: 3600)
        let cachedID: String
        do {
            let writer = try DiaryStore(folder: folder)
            try writer.record(sample(h), events: [])
            try writer.record(sample(h.addingTimeInterval(60)), events: [])
            try writer.record(sample(h.addingTimeInterval(3600)), events: [])
            cachedID = try writer.load(firstHour, machine: "local", useHours: true)[0].id
        }
        let reopened = try DiaryStore(folder: folder, create: false)
        try reopened.record(sample(h.addingTimeInterval(3660)), events: [])
        try reopened.record(sample(h.addingTimeInterval(7200)), events: [])
        let cached = try reopened.load(hours, machine: "local", useHours: true)
        let original = try reopened.load(hours, machine: "local")
        precondition(cached.first?.id == cachedID)
        precondition(cached.count == 2 && cached.allSatisfy { $0.stats[.awake] == 120 } && original.count == 4)
        try DiaryStore(reading: reopened.url).snapshot { reader in
            let before = try reader.timeline(hours, machine: "local")
            try reopened.save([sample(h.addingTimeInterval(70))])
            let during = try reader.timeline(hours, machine: "local")
            precondition(before.count == 4 && during.count == 4)
        }
        let after = try reopened.timeline(hours, machine: "local")
        precondition(after.count == 5)

        var eastern = Calendar(identifier: .gregorian)
        eastern.timeZone = TimeZone(identifier: "America/New_York")!
        for (month, day, hours) in [(3, 10, 23), (11, 3, 25)] {
            let date = eastern.date(from: DateComponents(year: 2024, month: month, day: day))!
            let dst = eastern.dateInterval(of: .day, for: date)!
            precondition(dst.duration == Double(hours * 3600))
            try store.save([sample(dst.start), sample(dst.end.addingTimeInterval(-1)), sample(dst.end)])
            for _ in 0...1 {
                let report = try store.report(dst, machine: "local", section: .year, calendar: eastern)
                precondition(report.days.count == 1 && report.total.stats.n(.awake) == 120)
            }
        }
        print("PASS  probe cadence / daily and hourly summaries / DST / replay / late edits / multiple Macs")
    }

    private static func appMonthChecks() throws {
        let store = try DiaryStore(folder: temp.appendingPathComponent("months"))
        let first = cal.date(from: DateComponents(year: 2024, month: 1, day: 1))!
        let year = cal.dateInterval(of: .year, for: first)!
        var samples: [Frame] = []
        for (i, offset) in [0, 0, 18, 31, 59, 60, 210, 365].enumerated() {
            let day = cal.date(byAdding: .day, value: offset, to: first)!
            var row = sample(day.addingTimeInterval(Double(60 * i)), n: i)
            if i == 3 { row.apps.removeValue(forKey: "Codex\tCodex") }
            if i % 2 == 0 {
                var helper = AppUsage(name: "Codex", process: "Helper", system: true)
                helper.stats[.cpu] = 13
                helper.stats[.write] = 120
                row.include(helper)
            }
            samples.append(row)
        }
        try store.save(samples)
        let reference = try store.report(year, machine: "local", section: .apps)
        func verify(_ report: Report, detail: Bool) {
            precondition(report.rows.map(\.date) == reference.rows.map(\.date))
            precondition(report.days.count == 7 && report.total.keys == reference.total.keys)
            precondition(report.groups.count == reference.groups.count)
            for (name, app) in reference.groups {
                let found = report.groups[name]!
                precondition(found.system == app.system)
                for key in Metric.allCases {
                    precondition(abs(found.stats.n(key) - app.stats.n(key)) < 0.00001)
                }
            }
            if detail {
                precondition(report.total.apps.count == 2)
                precondition(report.total.apps["Codex\tHelper"]?.stats[.write] == 480)
                for (row, expected) in zip(report.rows, reference.rows) {
                    precondition(row.groups.count <= 1 && row.groups["Codex"]?.stats == expected.groups["Codex"]?.stats)
                }
            } else {
                precondition(report.total.apps.isEmpty && report.rows.allSatisfy { $0.groups.isEmpty })
            }
        }
        verify(try store.applicationReport(year, machine: "local", selected: nil), detail: false)
        let incomplete = try store.missingPeriod(.month, before: year.end, machine: "local")
        try store.prepareAppMonth(incomplete!, machine: "local")
        verify(try store.applicationReport(year, machine: "local", selected: "Codex"), detail: true)
        let pending = try store.missingPeriod(.month, before: year.end, machine: "local")
        precondition(pending == nil)
        let reader = try DiaryStore(reading: store.url, publish: { _ in preconditionFailure("Unexpected cache miss") })
        verify(try reader.applicationReport(year, machine: "local", selected: nil), detail: false)
        verify(try reader.applicationReport(year, machine: "local", selected: "Codex"), detail: true)
        for section in [Section.year, .overview] {
            let overview = try reader.report(year, machine: "local", section: section)
            precondition(overview.rows.map(\.date) == reference.rows.map(\.date))
            precondition(overview.groups["Codex"]?.stats[.foreground] == reference.groups["Codex"]?.stats[.foreground])
            precondition(overview.total.stats[.awake] == reference.total.stats[.awake])
        }
        let unknown = try reader.applicationReport(year, machine: "local", selected: "Missing")
        precondition(unknown.total.apps.isEmpty && unknown.groups.count == reference.groups.count)
        let partial = DateInterval(start: samples[1].date, end: samples.last!.date)
        let subset = try store.applicationReport(partial, machine: "local", selected: "Codex")
        precondition(subset.total.stats.n(.awake) == 360 && subset.total.apps["Codex\tHelper"]?.stats[.write] == 360)
        _ = try store.applicationReport(year, machine: nil, selected: nil)
        let remote = sample(first.addingTimeInterval(120), machine: "second")
        _ = try store.merge(Archive(computers: ["second": "Test"], records: [remote]), excluding: "local")
        let combined = try store.applicationReport(year, machine: nil, selected: "Codex")
        precondition(combined.total.stats.n(.awake) == 540)
        let later = sample(cal.date(byAdding: .day, value: 12, to: first)!)
        try store.save([later])
        let local = try store.applicationReport(year, machine: "local", selected: nil)
        let all = try store.applicationReport(year, machine: nil, selected: nil)
        precondition(local.days.count == 8 && all.total.stats.n(.awake) == 600)
        try store.remove(DateInterval(start: later.date, duration: 1), machine: "local")
        verify(try store.applicationReport(year, machine: "local", selected: "Codex"), detail: true)
        print("PASS  sampling levels / annual application list / selective detail / leap day / imports / late edits")
    }

    @MainActor static func concurrentRead() throws {
        let folder = temp.appendingPathComponent("concurrency")
        prefs.set(folder, forKey: "storage")
        prefs.set("local", forKey: "device")
        let store = try DiaryStore(folder: folder)
        let range = Period.today.interval(at: now)
        try store.save([sample(now)])
        let recorder = Recorder(defaults: prefs, testMode: true)
        recorder.start()
        defer { recorder.finish() }
        let began = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        let write = DispatchSemaphore(value: 0)
        let request = recorder.read({ db in
            let first = try db.timeline(range, machine: "local")
            began.signal()
            guard resume.wait(timeout: .now() + 5) == .success else { throw DiaryError("Timed out") }
            let second = try db.timeline(range, machine: "local")
            return first.count == 1 && second.count == 1
        }) { _ in preconditionFailure("Cancelled reader delivered a stale result") }
        precondition(began.wait(timeout: .now() + 5) == .success)
        recorder.work(
            { writer in
                try writer.save([sample(now)])
                write.signal()
            }, then: { _ in })
        precondition(write.wait(timeout: .now() + 2) == .success)
        request.cancel()
        resume.signal()
        var received = false
        recorder.read({ try $0.timeline(range, machine: "local").count }) { result in
            received = (try? result.get()) == 2
        }
        let deadline = Date().addingTimeInterval(5)
        while !received && Date() < deadline { pump(0.02) }
        precondition(received)
        let releaseProbe = DispatchSemaphore(value: 0)
        let probeStarted = DispatchSemaphore(value: 0)
        recorder.simulateProbe {
            probeStarted.signal()
            precondition(releaseProbe.wait(timeout: .now() + 10) == .success)
        }
        precondition(probeStarted.wait(timeout: .now() + 5) == .success)
        var refreshed = false
        var displayed = false
        recorder.read(purpose: .refresh, { try $0.timeline(range, machine: "local").count }) { result in
            refreshed = (try? result.get()) == 2
        }
        recorder.read({ try $0.timeline(range, machine: "local").count }) { result in
            displayed = (try? result.get()) == 2
        }
        let limit = Date().addingTimeInterval(5)
        while !displayed && Date() < limit { pump(0.02) }
        precondition(displayed && !refreshed)
        releaseProbe.signal()
        while !refreshed && Date() < limit { pump(0.02) }
        precondition(refreshed)
        print("PASS  concurrent WAL reader / writer / cancellation / slow probe / explicit refresh ordering")
    }
}
