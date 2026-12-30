import AppKit

@main
struct Checks {
    static let fm = FileManager.default
    static let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    static let domain = "MacDiaryTest-" + UUID().uuidString
    static let prefs = UserDefaults(suiteName: domain)!
    static let cal = Calendar.current
    static let now = Date()
    static func sample(_ date: Date, machine: String = "local", n: Int = 0) -> Frame {
        var row = Frame(machine: machine, date: date)
        let factor = Double(n % 7 + 1)
        row.stats[.awake] = 60
        row.stats[.active] = 46
        row.stats[.cpu] = 11 + factor * 7
        row.stats[.gpu] = 9 + factor
        row.stats[.swap] = 1024 * 1024 * factor * 10
        row.stats[.memory] = 8e9 + factor * 1e8
        row.stats[.memoryPeak] = row.stats[.memory]
        row.stats[.swapPeak] = row.stats[.swap]
        row.stats[.keys] = factor * 10
        row.keys = ["0": n, "49": 7, "1": 30, "55": 2]
        row.stats[.clicks] = factor * 3
        row.stats[.movement] = factor * 2.5
        row.stats[.write] = 1e8 * factor
        row.stats[.read] = 1e8 * factor * factor
        row.stats[.down] = 22345
        row.stats[.up] = 1234
        row.stats[.level] = 75
        var drive = Drive(id: "test", name: "Example SSD", bsd: "disk0", link: "内置", firmware: "1.0")
        drive.stats[.write] = row.stats[.write]
        drive.stats[.read] = row.stats[.read]
        drive.stats[.lifeWrite] = 300e9
        drive.stats[.temperature] = 38
        drive.stats[.health] = 97
        row.drives[drive.id] = drive
        for name in ["Editor", "Codex", "Safari"] {
            var app = AppUsage(name: name, process: name, system: false)
            app.stats[.foreground] = name == "Codex" ? 32 : 14
            app.stats[.active] = 12
            app.stats[.cpu] = factor
            app.stats[.write] = factor * 5e6
            app.stats[.read] = factor * 5e7
            app.stats[.memoryPeak] = 100e6
            app.stats[.down] = factor * 1e6
            row.include(app)
        }
        return row
    }
    static func core() throws {
        let store = try DiaryStore(folder: temp.appendingPathComponent("store"))
        try store.register("local", name: "Example")
        let hour = cal.dateInterval(of: .hour, for: now)!.start
        let rows = (0..<24).map { sample(hour.addingTimeInterval(Double($0) * 60), n: $0) }
        let before = Frame.total(rows)
        precondition(before.stats.n(.awake) == 1440 && before.drives["test"]!.stats.n(.lifeWrite) == 300e9)
        let inserted = try store.save(rows)
        let ignored = try store.save(rows)
        precondition(inserted == rows.count && ignored == 0)
        let interval = Period.today.interval()
        let loaded = try store.load(interval)
        precondition(loaded.count == 24 && Frame.total(loaded).stats == before.stats)
        try store.cacheCompletedHour(at: hour.addingTimeInterval(3600), machine: "local")
        let hourly = try store.load(interval, machine: "local", useHours: true)
        precondition(hourly.count == 1 && hourly[0].origin == .hour)
        precondition(hourly[0].stats == before.stats)
        let index = try store.timeline(interval, machine: "local")
        let item = try store.entry(index[5])
        precondition(index.count == 24 && item.stats == rows[5].stats)
        let extra = sample(hour.addingTimeInterval(47))
        try store.save([extra])
        let invalidated = try store.load(interval, machine: "local", useHours: true)
        precondition(invalidated.count == 25)
        _ = try store.remove(DateInterval(start: extra.date, duration: 1), machine: "local")
        let old = sample(cal.date(byAdding: .day, value: -40, to: hour)!)
        var old2 = old
        old2.id = "second"
        old2.date.addTimeInterval(1)
        try store.save([old, old2])
        try store.rollUp(machine: "local", before: cal.date(byAdding: .day, value: -30, to: now)!)
        let all = try store.load(Period.all.interval())
        precondition(all.count == rows.count + 1 && all[0].origin == .hour && all[0].stats.n(.awake) == 120)
        let copy = try store.copy(to: temp.appendingPathComponent("copy"))
        let moved = try copy.load(Period.all.interval())
        precondition(moved.count == all.count)
        let other = sample(hour, machine: "other")
        let archive = Archive(computers: ["other": "Other Mac"], records: [other])
        let first = try copy.merge(archive, excluding: "local")
        let again = try copy.merge(archive, excluding: "local")
        precondition(first == 1 && again == 0)
        let removed = try copy.remove(interval, machine: "local")
        let keep = try copy.load(interval)
        precondition(removed == rows.count && keep.count == 1 && keep[0].machine == "other")
        let boundary = DateInterval(start: hour, end: hour.addingTimeInterval(60))
        let one = try store.load(boundary)
        precondition(one.count == 1)
        var firstRow = rows[0]
        var helper = AppUsage(name: "Codex", process: "Helper", system: false)
        helper.stats[.cpu] = 30
        helper.stats[.memoryPeak] = 110e6
        firstRow.include(helper)
        let combined = Frame.total([firstRow, rows[1]])
        precondition(combined.groups["Codex"]!.stats.n(.memoryPeak) == 210e6)
        precondition(combined.groups["Codex"]!.stats.n(.cpu) == 16.5)
        precondition(combined.loadByForegroundApp?["Codex"]?[.write] == 3e8)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let spring = calendar.date(from: DateComponents(year: 2024, month: 3, day: 10))!
        precondition(Period.today.interval(at: spring, calendar: calendar).duration == 23 * 3600)
        let system = """
            2024-02-01 09:00:00	SystemIO {
                absoluteTime = 100;
                diskBytesWritten = 100;
            }
            2024-02-01 09:01:00	SystemIO {
                absoluteTime = 200;
                diskBytesWritten = 130;
            }
            2024-02-01 09:02:00	SystemIO {
                absoluteTime = 15;
                diskBytesWritten = 1;
            }
            """
        let imported = HistoryImporter(machine: "local", cutoff: Date.distantFuture, enabled: [.disks]).parseSystem(
            system)
        precondition(imported.count == 1 && imported.first?.stats[.write] == 30)
        var alerts = Alerts()
        var config = Preferences(prefs)
        config.budgets = ["test": Budget(daily: 0.2)]
        let firstEvents = alerts.evaluate(rows[0], devices: ["Device"], prefs: config)
        let warnings = alerts.evaluate(rows[1], devices: [], prefs: config)
        precondition(firstEvents.isEmpty && warnings.count == 2)
        let none = alerts.evaluate(rows[2], devices: [], prefs: config)
        precondition(none.isEmpty)
        precondition(!Preferences(prefs).enabled.contains(.keyboard))
        let archiveURL = temp.appendingPathComponent("Archive.json")
        try Writer.export(store: store, range: interval, machine: "local", format: 1, to: archiveURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let saved = try decoder.decode(Archive.self, from: Data(contentsOf: archiveURL))
        precondition(saved.records.count == rows.count && saved.computers["local"] == "Example")
        let csvURL = temp.appendingPathComponent("Records.csv")
        try Writer.export(store: store, range: interval, machine: "local", format: 0, to: csvURL)
        let text = try String(contentsOf: csvURL, encoding: .utf8)
        precondition(text.contains("\"machine\"") && text.contains("\"process\"") && text.contains("\"drive\""))
        try Writer.export(
            store: store, range: interval, machine: "local", format: 3, to: temp.appendingPathComponent("Drives.txt"))
        var input = Activity()
        input.countKey(0, isRepeat: false, isShortcut: false)
        input.countKey(0, isRepeat: false, isShortcut: true)
        input.countKey(0, isRepeat: true, isShortcut: false)
        precondition(
            input.keys == ["0": 2] && input.stats[.keys] == 2 && input.stats[.repeats] == 1
                && input.stats[.shortcuts] == 1)
        let csv = Writer.csv([rows[0]])
        precondition(csv.contains("Example SSD") && csv.contains("Codex"))
        print("PASS  ranges / counters / roll-up / alerts / SQLite / relocation / archive / deletion / CSV")
    }

    @MainActor static func pump(_ seconds: Double = 0.11) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }
    @MainActor static func gui(_ out: URL) throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        prefs.set("local", forKey: "device")
        let path = temp.appendingPathComponent("gui")
        prefs.set(path, forKey: "storage")
        let db = try DiaryStore(folder: path)
        var data = (0..<90).map { sample(cal.startOfDay(for: now).addingTimeInterval(3600 + Double($0) * 60), n: $0) }
        data.append(
            Frame(
                machine: "local", date: cal.startOfDay(for: now).addingTimeInterval(3721), origin: .event,
                event: DiaryEvent("测试事件", "示例硬盘")))
        try db.save(data)
        let recorder = Recorder(defaults: prefs, testMode: true)
        let delegate = Application(recorder: recorder)
        delegate.configure()
        recorder.start()
        delegate.openWindow()
        pump(0.4)
        let shell = delegate.main!
        let dashboard = shell.dashboard
        let window = shell.window!
        precondition(delegate.status?.button?.image != nil && app.activationPolicy() == .accessory)
        func contains(_ view: NSView, title: String) -> Bool {
            if let label = view as? NSTextField, label.stringValue.contains(title) { return true }
            return view.subviews.contains { contains($0, title: title) }
        }
        func waitForPage(_ title: String, action: () -> Void) {
            let previous = dashboard.stack.arrangedSubviews.first
            let deadline = Date().addingTimeInterval(10)
            action()
            while Date() < deadline {
                pump(0.04)
                if let heading = dashboard.stack.arrangedSubviews.first, heading !== previous,
                    contains(heading, title: title), dashboard.errorText == nil
                {
                    window.contentView?.layoutSubtreeIfNeeded()
                    return
                }
            }
            preconditionFailure("页面未载入 \(title)")
        }
        for section in Section.allCases {
            waitForPage(section.title) { shell.navigate(section) }
            if section == .replay {
                let limit = Date().addingTimeInterval(5)
                while dashboard.replayTime?.stringValue.isEmpty != false && Date() < limit { pump(0.05) }
                precondition(dashboard.replayTime?.stringValue.contains("本地采样") == true)
            }
            window.displayIfNeeded()
            let size = dashboard.page.bounds.size
            print("render \(section) \(size) rows \(dashboard.report.rows.count)")
            precondition(size.height > 80 && size.width > 610 && size.height < 9000)
            let png = try Writer.png(window.contentView!.superview!)
            try png.write(to: out.appendingPathComponent("\(section).png"))
            if section == .disks {
                dashboard.driveID = "test"
                dashboard.render()
                pump()
            }
            if section == .apps {
                dashboard.appName = "Codex"
                dashboard.render()
                pump()
            }
        }
        window.setContentSize(.init(width: 880, height: 585))
        waitForPage("区间概览") {
            shell.navigate(.overview)
            dashboard.select(.custom)
        }
        try Writer.png(window.contentView!.superview!).write(to: out.appendingPathComponent("small.png"))
        try Writer.png(dashboard.page).write(to: out.appendingPathComponent("page.png"))
        window.appearance = NSAppearance(named: .darkAqua)
        waitForPage("硬盘日记") { shell.navigate(.disks) }
        try Writer.png(window.contentView!.superview!).write(to: out.appendingPathComponent("dark.png"))
        for period in Period.allCases {
            waitForPage("硬盘日记") { dashboard.select(period) }
            precondition(dashboard.period == period)
        }
        waitForPage("应用日记") { shell.navigate(.apps) }
        let trace = FolderTrace(temp)
        dashboard.trace = trace
        trace.start { _, _ in }
        window.close()
        pump()
        precondition(dashboard.trace == nil)
        precondition(!window.isVisible && delegate.status != nil)
        delegate.openWindow()
        pump()
        precondition(window.isVisible)
        window.close()
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        print("PASS  menu bar / open / all pages / detail views / resize / PNG / close / reopen")
    }

    @MainActor static func live() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let path = temp.appendingPathComponent("monitor")
        prefs.set(path, forKey: "storage")
        prefs.set(false, forKey: "record.\(Section.mouse.rawValue)")
        prefs.set(false, forKey: "record.\(Section.keyboard.rawValue)")
        prefs.set(15, forKey: "interval")
        let db = try DiaryStore(folder: path)
        let recorder = Recorder(defaults: prefs)
        let delegate = Application(recorder: recorder)
        delegate.configure()
        recorder.start()
        delegate.openWindow()
        pump(3)
        recorder.sample()
        pump(2)
        guard let last = recorder.latest, last.stats[.cpu] != nil else {
            throw DiaryError("Missing CPU or failed to sample")
        }
        print(
            "LIVE CPU \(last.stats.text(.cpu)), memory \(last.stats.text(.memory)), temperature \(last.stats.text(.temperature)), GPU \(last.stats.text(.gpu)), network \(last.stats.text(.down)), drives \(last.drives.count), processes \(last.apps.count)"
        )
        guard let shell = delegate.main else { throw DiaryError("Missing window") }
        for s in [Section.settings, .performance, .disks, .apps, .overview] {
            shell.navigate(s)
            pump(0.5)
        }
        if CommandLine.arguments.contains("--inspect") { pump(85) }
        recorder.togglePause()
        pump(0.5)
        precondition(recorder.paused)
        recorder.togglePause()
        pump(0.5)
        precondition(!recorder.paused)
        shell.close()
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        let frames = try db.load(Period.today.interval())
        precondition(frames.count > 2 && frames.allSatisfy { $0.keys.isEmpty && $0.stats[.clicks] == nil })
        print("PASS  live sampling / app lifecycle / pause and resume / disabled input modules")
    }

    @MainActor static func main() throws {
        defer {
            prefs.removePersistentDomain(forName: domain)
            try? fm.removeItem(at: temp)
        }
        try core()
        if CommandLine.arguments.contains("--live") { try live() }
        if let index = CommandLine.arguments.firstIndex(of: "--ui") {
            let folder = URL(fileURLWithPath: CommandLine.arguments[index + 1], isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try gui(folder)
        }
    }
}
