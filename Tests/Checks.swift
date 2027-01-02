import AppKit
import IOKit.pwr_mgt
import QuartzCore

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
        precondition(RatioRing.share(45, of: 60) == 0.75)
        precondition(RatioRing.share(0, of: 20) == 0)
        precondition(RatioRing.share(nil, of: 10) == nil && RatioRing.share(0, of: 0) == nil)
        precondition(RatioRing.share(90, of: 60) == nil && RatioRing.share(.nan, of: 60) == nil)
        precondition(Trend.axisMaximum(97, metric: .health) == 100)
        precondition(Trend.axisMaximum(1, metric: .clicks) == 4)
        precondition(Trend.axisMaximum(185, metric: .cpu) >= 185)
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
        prefs.removeObject(forKey: "interval")
        prefs.removeObject(forKey: "samplingLevel")
        let db = try DiaryStore(folder: path)
        var data = (0..<90).map { i -> Frame in
            var frame = sample(cal.startOfDay(for: now).addingTimeInterval(3600 + Double(i) * 60), n: i)
            frame.keys = ["0": Int(frame.stats.n(.keys)) - 9, "49": 5, "1": 3, "55": 1]
            frame.stats[.shortcuts] = 1
            frame.stats[.repeats] = Double(i % 4)
            frame.stats[.left] = Double(i % 9)
            frame.stats[.right] = Double(i % 3)
            frame.keyboardByApp = ["Notes": KeyboardSummary(keys: ["1": 3], left: i % 9, right: i % 3)]
            let load = (1 + sin(Double(i) * 0.16)) / 2
            let cpu = 5 + load * 30 + Double((i * 23) % 17)
            frame.stats[.cpu] = cpu
            frame.stats[.cpuPeak] = cpu
            frame.stats[.thermal] = 0
            frame.stats[.temperature] = 44 + load * 12
            frame.stats[.fan] = 1200 + 500 * load
            frame.stats[.pressure] = 1
            frame.stats[.compressed] = 1.2e9
            frame.stats[.swapIn] = 1e6 * load
            frame.stats[.swapOut] = 3e6 * load
            frame.stats[.down] = 1e5 * (0.2 + pow(load, 4)) * Double(1 + i % 4)
            frame.stats[.read] = frame.stats.n(.down) * 800 + 3e7 * Double(i % 5)
            frame.stats[.write] = 2e7 * Double(i % 4) + 1e8 * (1 - load)
            frame.drives["test"]?.stats[.read] = frame.stats[.read]
            frame.drives["test"]?.stats[.write] = frame.stats[.write]
            frame.drives["test"]?.smart = SMARTStatus(checked: frame.date, succeeded: frame.date)
            frame.drives["test"]?.stats[.readOps] = 100
            frame.drives["test"]?.stats[.writeOps] = 80
            frame.drives["test"]?.stats[.iops] = 3
            frame.stats[.userCPU] = cpu * 0.7
            frame.stats[.kernelCPU] = cpu * 0.3
            frame.stats[.idleCPU] = 100 - cpu
            frame.stats[.renderer] = 11
            frame.stats[.gpuMemory] = 2e9
            frame.stats[.wired] = 2e9
            frame.stats[.pageIn] = 250000
            frame.stats[.voltage] = 11000
            var net = Values()
            net[.down] = frame.stats[.down]
            net[.up] = frame.stats[.up]
            net[.packetsIn] = 1024
            net[.packetsOut] = 512
            frame.telemetry = Telemetry(interfaces: ["en0": net], sensors: ["Tp00": 45, "Tg0H": 41, "F0Ac": 1100],
                                        thermalAt: frame.date, trafficAt: frame.date, trafficFailed: false)
            frame.stats[.health] = 93
            frame.stats[.cycles] = 104
            frame.stats[.charges] = i == 40 ? 1 : 0
            frame.stats[.charging] = i >= 40 ? 1 : 0
            frame.stats[.level] = i < 40 ? 75 - Double(i / 4) : 65 + Double((i - 40) / 2)
            frame.stats[.left] = frame.stats.n(.clicks) - 2
            frame.stats[.right] = 2
            frame.stats[.other] = 0
            frame.stats[.scroll] = 6 * load
            var helper = AppUsage(name: "BackgroundHelper", process: "Helper", system: true)
            helper.stats[.write] = 1e6
            frame.include(helper)
            return frame
        }
        data.append(Frame(id: "app-01", machine: "local", date: cal.startOfDay(for: now).addingTimeInterval(30),
                          origin: .event, event: DiaryEvent("切入前台", "Example")))
        let firstDay = cal.dateInterval(of: .year, for: cal.date(byAdding: .year, value: -1, to: now)!)!.start
        for day in 0..<120 {
            var frame = sample(cal.date(byAdding: .day, value: day, to: firstDay)!, n: day)
            frame.stats[.awake] = 3600 * Double(1 + day % 8)
            frame.stats[.active] = frame.stats.n(.awake) * (day < 60 ? 0.72 : 0.5)
            frame.stats[.swapOut] = day < 60 ? 3e6 : 5e6
            frame.stats[.keys] = Double(day < 60 ? 2_100 : 4_200)
            data.append(frame)
        }
        data.append(
            Frame(
                machine: "local", date: cal.startOfDay(for: now).addingTimeInterval(3721), origin: .event,
                event: DiaryEvent("测试事件", "示例硬盘")))
        try db.save(data)
        let recorder = Recorder(defaults: prefs, testMode: true)
        let delegate = Application(recorder: recorder)
        delegate.configure()
        recorder.start()
        // Let AppKit position the status item before anchoring a popover to it.
        pump(0.5)
        delegate.status!.button!.performClick(nil)
        pump(1.3)
        let panel = delegate.panel!
        precondition(delegate.main == nil && panel.view.window?.isVisible == true)
        if #available(macOS 26, *) {
            precondition(descendants(NSGlassEffectView.self, in: panel.view).isEmpty)
        }
        func spinningIcons() -> Set<StatusIcon> {
            Set(panel.icons.compactMap { icon, button in
                let view = descendants(StatusIconView.self, in: button).first!
                return view.layer?.sublayers?.contains { $0.animation(forKey: "spin") != nil } == true ? icon : nil
            })
        }
        let selected = recorder.preferences.statusIcon
        let other = StatusIcon.allCases.first { $0 != selected }!
        let allowsMotion = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        func pointerEvent(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.enterExitEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                                   windowNumber: panel.view.window!.windowNumber, context: nil,
                                   eventNumber: 1, trackingNumber: 1, userData: nil)!
        }
        for button in panel.icons.values { button.mouseExited(with: pointerEvent(.mouseExited)) }
        precondition(descendants(StatusIconView.self, in: panel.view).count == StatusIcon.allCases.count)
        precondition(spinningIcons() == (allowsMotion ? [selected] : []))
        panel.icons[other]!.mouseEntered(with: pointerEvent(.mouseEntered))
        precondition(spinningIcons() == (allowsMotion ? [selected, other] : []))
        precondition(Preferences(prefs).statusIcon == selected)
        panel.icons[other]!.mouseExited(with: pointerEvent(.mouseExited))
        precondition(spinningIcons() == (allowsMotion ? [selected] : []))
        panel.icons[other]!.performClick(nil)
        precondition(spinningIcons() == (allowsMotion ? [other] : []))
        panel.icons[selected]!.performClick(nil)
        precondition(spinningIcons() == (allowsMotion ? [selected] : []))
        let panelFrame = panel.view.window!.frame
        let size = panel.view.fittingSize
        let recordingFrame = panel.recording.convert(panel.recording.bounds, to: panel.view)
        let longWarning = String(repeating: "硬盘温度偏高", count: 8)
        for warning in ["内存压力升高", longWarning, nil] {
            panel.updateNotice(warning: warning, failure: nil)
            pump()
            precondition(panel.notice.title == (warning ?? ""))
            precondition(panel.view.window?.frame == panelFrame && panel.view.fittingSize == size)
            precondition(panel.recording.convert(panel.recording.bounds, to: panel.view) == recordingFrame)
            precondition(panel.notice.frame.minX > panel.open.frame.maxX)
        }
        print("PASS  fixed panel size and control positions with and without alerts")
        let keyboardFrame = panel.keyboard.convert(panel.keyboard.bounds, to: panel.view)
        panel.showKeyboardTotals(keys: 1_234_567, clicks: 789_123)
        panel.view.layoutSubtreeIfNeeded()
        precondition(panel.view.fittingSize == size, "Panel size changed from \(size) to \(panel.view.fittingSize)")
        let updatedFrame = panel.keyboard.convert(panel.keyboard.bounds, to: panel.view)
        precondition(updatedFrame == keyboardFrame, "Entry moved from \(keyboardFrame) to \(updatedFrame)")
        precondition(panel.keyboard.toolTip?.contains(Fmt.number(1_234_567)) == true)
        precondition(panel.keyboard.title == "键盘日记" && panel.keyAudio.imagePosition == .imageOnly)
        panel.keyAudio.performClick(nil)
        precondition(panel.keyAudio.state == .on && prefs.bool(forKey: KeySoundPreferences.isEnabledStorageKey))
        panel.keyAudio.performClick(nil)
        precondition(panel.keyAudio.state == .off)
        panel.showKeyboardTotals(keys: 3_570, clicks: 1_071)
        for mode in [NSAppearance.Name.aqua, .darkAqua] {
            panel.view.appearance = NSAppearance(named: mode)
            let backdrop = NSBox()
            backdrop.boxType = .custom
            backdrop.borderWidth = 0
            backdrop.fillColor = .windowBackgroundColor
            backdrop.frame = panel.view.bounds
            panel.view.addSubview(backdrop, positioned: .below, relativeTo: nil)
            pump()
            try Writer.png(panel.view).write(to: out.appendingPathComponent("status-\(mode.rawValue).png"))
            backdrop.removeFromSuperview()
        }
        let commands = descendants(PanelButton.self, in: panel.view).filter {
            ["MacDiary", "设置…", "退出 MacDiary"].contains($0.title)
        }
        precondition(commands.count == 3)
        for command in commands {
            let label = descendants(NSTextField.self, in: command).first!
            let icons = descendants(NSImageView.self, in: command)
            precondition(!icons.isEmpty && label.stringValue == command.title)
            var visible = NSRect.null
            for child in [label] + icons.map({ $0 as NSView }) {
                let rect = command.convert(child.alignmentRect(forFrame: child.frame), from: child.superview)
                precondition(command.bounds.insetBy(dx: 10, dy: 6).contains(rect))
                visible = visible.union(command.convert(rect, to: panel.view))
            }
            // The outer control padding belongs to the hover area, not the resting content.
            let right = panel.view.bounds.maxX - visible.maxX
            if command.title != "退出 MacDiary" { precondition((14...18).contains(visible.minX)) }
            if command.title == "退出 MacDiary" { precondition((14...18).contains(right)) }
            if command === panel.open {
                precondition((14...18).contains(panel.view.bounds.maxY - visible.maxY))
            } else {
                precondition((14...18).contains(visible.minY))
            }
        }
        panel.open.performClick(nil)
        pump(0.4)
        precondition(panel.open.state == .off)
        precondition(spinningIcons().isEmpty)
        print("PASS  inline icon rotation / hover without selection / switching / stop on close")
        let shell = delegate.main!
        let dashboard = shell.dashboard
        let window = shell.window!
        // The test process can restore the last run's compact window.
        window.setContentSize(.init(width: 1160, height: 812))
        window.appearance = NSAppearance(named: .aqua)
        precondition(delegate.status?.button?.image != nil && app.activationPolicy() == .accessory)
        func descendants<T: NSView>(_ type: T.Type, in root: NSView) -> [T] {
            root.subviews.flatMap { view in
                if let match = view as? T { return [match] }
                return descendants(type, in: view)
            }
        }
        func checkToolbar() {
            let pane = dashboard.view
            let material = pane.subviews.compactMap { $0 as? NSVisualEffectView }.first { $0.material == .titlebar }!
            let line = pane.subviews.compactMap { $0 as? NSBox }.first { $0.boxType == .separator }!
            let safeTop = pane.safeAreaLayoutGuide.frame.maxY
            precondition(dashboard.scroll.contentInsets.top > 0 && material.frame.height > 0)
            precondition(material.blendingMode == .withinWindow && material.state == .active)
            precondition(material.frame.maxY == pane.bounds.maxY && material.frame.minY == safeTop)
            precondition(material.frame.width == pane.bounds.width && line.frame.width == pane.bounds.width)
            precondition(abs(line.alignmentRect(forFrame: line.frame).minY - safeTop) < 1)
        }
        func snapshot(_ name: String) throws {
            window.contentView?.layoutSubtreeIfNeeded()
            try Writer.png(dashboard.page).write(to: out.appendingPathComponent(name + ".png"))
        }
        func contains(_ view: NSView, title: String) -> Bool {
            if let label = view as? NSTextField, label.stringValue.contains(title) { return true }
            return view.subviews.contains { contains($0, title: title) }
        }
        func button(_ title: String) -> ActionButton? {
            descendants(ActionButton.self, in: dashboard.page).first { $0.title == title }
        }
        func checkDetail(_ panel: Dashboard.Detail) throws {
            let parent = dashboard.section
            guard let open = button(panel.rawValue) else { preconditionFailure("缺少入口 " + panel.rawValue) }
            open.performClick(nil)
            pump()
            precondition(dashboard.detail == panel && contains(dashboard.page, title: panel.rawValue))
            try snapshot("detail-\(panel)")
            guard let back = button(parent.title) else { preconditionFailure("缺少返回按钮") }
            back.performClick(nil)
            pump()
            precondition(dashboard.detail == nil && dashboard.section == parent && button(panel.rawValue) != nil)
        }
        func waitForPage(_ title: String, action: () -> Void) {
            let previous = dashboard.stack.arrangedSubviews.first
            let deadline = Date().addingTimeInterval(10)
            action()
            while Date() < deadline {
                pump(0.04)
                if let heading = dashboard.stack.arrangedSubviews.first, heading !== previous,
                    contains(heading, title: title), !contains(heading, title: "正在读取"), dashboard.errorText == nil
                {
                    window.contentView?.layoutSubtreeIfNeeded()
                    return
                }
            }
            preconditionFailure("页面未载入 \(title)，当前 \(dashboard.section) \(dashboard.errorText ?? "")")
        }
        for section in Section.allCases {
            waitForPage(section.title) { shell.navigate(section) }
            if section == .replay {
                let limit = Date().addingTimeInterval(5)
                while dashboard.player?.source.stringValue.isEmpty != false && Date() < limit { pump(0.05) }
                precondition(dashboard.player?.source.stringValue.contains("本地采样") == true)
            }
            window.displayIfNeeded()
            checkToolbar()
            let size = dashboard.page.bounds.size
            print("render \(section) \(size) rows \(dashboard.report.rows.count)")
            precondition(size.height > 80 && size.width > 610 && size.height < 9000)
            let png = try Writer.png(window.contentView!.superview!)
            try png.write(to: out.appendingPathComponent("\(section).png"))
            try snapshot("\(section)-page")
            let hasDates = window.toolbar?.items.contains { $0.view === shell.dates } == true
            precondition(hasDates == (section != .settings && section != .year))
            switch section {
            case .overview:
                precondition(descendants(RatioRing.self, in: dashboard.page).count == 1)
                precondition(descendants(Sparkline.self, in: dashboard.page).count == 3)
                precondition(button("导入系统历史…") == nil)
                // A full four-row ranking used to push all extra height below the activity footer.
                let original = dashboard.report
                var extra = AppUsage(name: "Notes", process: "Notes", system: false)
                extra.stats[.foreground] = 120
                let apps = (original.groups.values.filter { $0.stats.n(.foreground) > 0 } + [extra]).sorted { $0.name < $1.name }
                window.setContentSize(.init(width: 1046, height: 840))
                for count in [4, 2, 1] {
                    dashboard.report.groups = Dictionary(uniqueKeysWithValues: apps.prefix(count).map { ($0.name, $0) })
                    dashboard.render()
                    pump()
                    let pair = descendants(CardPair.self, in: dashboard.page).first!
                    precondition(pair.isSideBySide && dashboard.report.groups.count == count)
                    let activity = pair.subviews[0]
                    let ring = descendants(RatioRing.self, in: activity).first!
                    let circle = ring.convert(ring.bounds, to: activity)
                    let footer = (activity.subviews[0] as! NSStackView).arrangedSubviews.last!
                    let bottom = footer.convert(footer.bounds, to: activity).minY
                    let insets = [circle.minX, activity.bounds.maxY - circle.maxY, bottom]
                    precondition(insets.allSatisfy { abs($0 - UI.Space.section) <= 1 }, "概览内边距 \(insets)")
                    try snapshot("overview-ranking-\(count)")
                }
                dashboard.report = original
                window.setContentSize(.init(width: 1160, height: 812))
                dashboard.render()
                pump()
            case .replay:
                let player = dashboard.player!
                let slider = descendants(NSSlider.self, in: player).first!
                let play = descendants(ActionButton.self, in: player).first { $0.keyEquivalent == " " }!
                let speed = descendants(Choice.self, in: player).first!
                func shortcut(_ key: String, code: UInt16) {
                    let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                        windowNumber: window.windowNumber, context: nil, characters: key,
                        charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)!
                    precondition(window.performKeyEquivalent(with: event))
                }
                func waitForSample(_ index: Int) {
                    let limit = Date().addingTimeInterval(5)
                    while (player.index != index || dashboard.replayRequest != nil) && Date() < limit { pump(0.02) }
                    precondition(player.index == index && dashboard.replayRequest == nil)
                    precondition(contains(player, title: Fmt.date(dashboard.report.rows[index].date, "HH:mm:ss")))
                }
                func seek(_ index: Int) {
                    slider.doubleValue = Double(index)
                    slider.sendAction(slider.action, to: slider.target)
                }
                let last = dashboard.report.rows.count - 1
                precondition(player.index == last && contains(player, title: "Codex 前台 32 秒"))
                window.setContentSize(.init(width: 1580, height: 812))
                pump()
                let groups = descendants(CardPair.self, in: player.details)
                precondition(groups.count == 2 && groups.allSatisfy(\.isSideBySide))
                for list in descendants(DiaryTable.self, in: player.details) {
                    precondition(list.documentView!.bounds.width <= list.contentSize.width + 1)
                }
                try snapshot("replay-wide")
                window.setContentSize(.init(width: 1160, height: 812))
                pump()
                precondition(groups[0].isSideBySide && !groups[1].isSideBySide)
                dashboard.scroll.contentView.scroll(to: NSPoint(x: 0, y: 88))
                dashboard.scroll.reflectScrolledClipView(dashboard.scroll.contentView)
                pump()
                checkToolbar()
                try Writer.png(window.contentView!.superview!).write(to: out.appendingPathComponent("scrolled.png"))
                dashboard.scroll.contentView.scroll(to: NSPoint(x: 0, y: -dashboard.scroll.contentInsets.top))
                button("沉浸回放")!.performClick(nil)
                pump()
                precondition(player.isImmersive && player.bounds.height > 500 && player.details.superview == nil)
                precondition(slider.convert(slider.bounds, to: player).maxY < 110)
                try snapshot("immersive")
                speed.selectItem(at: 2)
                speed.sendAction(speed.action, to: speed.target)
                play.performClick(nil)
                waitForSample(0)
                precondition(player.isPlaying)
                waitForSample(1)
                shortcut(" ", code: 49)
                precondition(!player.isPlaying && player.details.arrangedSubviews.isEmpty)
                shortcut("\u{1b}", code: 53)
                pump()
                precondition(!player.isImmersive && player.details.superview != nil && player.index == 1)
                precondition(contains(player.details, title: "测试事件"))
                let step = descendants(ActionButton.self, in: player).first { $0.toolTip == "下一次采样" }!
                step.performClick(nil)
                waitForSample(2)
                seek(8)
                seek(27)
                seek(last - 1)
                waitForSample(last - 1)
                play.performClick(nil)
                waitForSample(last)
                precondition(!player.isPlaying)
                play.performClick(nil)
                seek(4)
                waitForSample(4)
                precondition(!player.isPlaying)
                play.performClick(nil)
                waitForPage("时间回溯") { dashboard.select(.yesterday) }
                precondition(!player.isPlaying && dashboard.player == nil && contains(dashboard.page, title: "暂无采样"))
                waitForPage("时间回溯") { dashboard.select(.today) }
            case .keyboard:
                try checkDetail(.keys)
                let keyboard = recorder.keyboard
                let store = keyboard.store
                keyboard.chooseOriginal(locations: keyDiaryLocations)
                pump(0.5)
                guard let sheet = window.attachedSheet else { preconditionFailure("Missing Key Diary sources") }
                try Writer.png(sheet.contentView!).write(to: out.appendingPathComponent("keyboard-import.png"))
                window.endSheet(sheet)
                pump(0.25)
                let blocked = KeyDiarySource.Location(title: keyDiaryLocations[0].title, folder: temp.appendingPathComponent("bad-key-diary"))
                keyboard.chooseOriginal(locations: [blocked, keyDiaryLocations[1]])
                pump(0.5)
                guard let limited = window.attachedSheet else { preconditionFailure("Missing unavailable source") }
                try Writer.png(limited.contentView!).write(to: out.appendingPathComponent("keyboard-import-limited.png"))
                window.endSheet(limited)
                pump(0.25)
                precondition(store.recordCount == 0 && !store.isDataTransferInProgress)
                keyboard.selectApp("Notes")
                precondition(keyboard.summary.keys == ["1": 270])
                keyboard.selectApp(nil)
                keyboard.changeMode(.live)
                pump(0.2)
                let pane = keyboard.pane!
                precondition(!store.liveAvailable && window.firstResponder === pane)
                func localKey(_ type: NSEvent.EventType, code: UInt16 = 0, flags: NSEvent.ModifierFlags = []) {
                    let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0,
                        windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                        isARepeat: false, keyCode: code)!
                    window.sendEvent(event)
                }
                localKey(.flagsChanged, code: 56, flags: .shift)
                localKey(.keyDown, flags: .shift)
                precondition(store.activeLiveKeyCodes == [0, 56])
                localKey(.flagsChanged, code: 56)
                precondition(store.activeLiveKeyCodes == [0] && store.activeLiveKeySummary == "A")
                store.clickKeycap(126)
                precondition(store.activeLiveKeyCodes == [0, 126])
                pump(0.2)
                precondition(store.activeLiveKeyCodes == [0])
                keyboard.keyboardEnabled = true
                keyboard.needsInputAccess = true
                pump()
                try snapshot("keyboard-local")
                keyboard.keyboardEnabled = false
                keyboard.needsInputAccess = false
                localKey(.keyUp)
                precondition(store.activeLiveKeys.isEmpty)
                localKey(.keyDown, code: 49)
                precondition(store.activeLiveKeyCodes == [49])
                window.makeFirstResponder(nil)
                precondition(store.activeLiveKeyCodes.isEmpty && store.recordCount == 0)
                window.makeFirstResponder(pane)
                keyboard.paused = true
                localKey(.keyDown)
                precondition(store.activeLiveKeyCodes.isEmpty)
                keyboard.paused = false
                store.setLiveAvailable(true)
                localKey(.keyDown)
                precondition(store.activeLiveKeyCodes.isEmpty)
                store.startRecording()
                store.clickKeycap(125)
                pump(0.2)
                precondition(store.activeLiveKeyCodes.isEmpty && store.recordCount == 0)
                print("PASS  focused keyboard preview / keycap clicks / focus loss / pause / no duplicate or recorded preview keys")
                let time = cal.startOfDay(for: now).addingTimeInterval(18_000)
                for (i, code) in [55, 0, 49, 48, 36, 1, 4, 5, 6, 20].enumerated() {
                    store.receive(.key(UInt16(code), .down, caps: false), app: "Notes", bundleID: "com.example",
                                  at: time.addingTimeInterval(Double(i) * 0.24))
                    store.receive(.key(UInt16(code), .up, caps: false), app: "Notes", bundleID: nil)
                }
                store.stopRecording()
                keyboard.receive(.key(55, .down, caps: false), app: "Notes", bundleID: nil, at: time)
                keyboard.receive(.key(0, .down, caps: false), app: "Notes", bundleID: nil, at: time)
                pump(0.24)
                try snapshot("keyboard-live")
                precondition(store.recordCount == 10 && store.activeLiveKeyCodes == [55, 0])
                keyboard.showFloating()
                pump()
                if let view = keyboard.floating?.contentView {
                    try Writer.png(view).write(to: out.appendingPathComponent("keyboard-floating.png"))
                }
                keyboard.floating?.orderOut(nil)
                store.setLiveAvailable(false)
                keyboard.showEditor()
                let editor = keyboard.editor!
                editor.setContentSize(.init(width: 850, height: 480))
                pump(0.24)
                try Writer.png(editor.contentView!).write(to: out.appendingPathComponent("keyboard-editor.png"))
                editor.close()
                keyboard.changeMode(.playback)
                waitForPage("键盘日记") { dashboard.select(.yesterday) }
                precondition(store.filteredRecordCount == 0 && dashboard.report.rows.isEmpty)
                waitForPage("键盘日记") { dashboard.select(.today) }
                precondition(store.filteredRecordCount == 10)
                store.setPlaybackRange(startFraction: 0.1, endFraction: 0.9)
                pump()
                precondition(store.playbackRecordCount == 8)
                try snapshot("keyboard-playback")
                keyboard.changeMode(.cinema)
                keyboard.video.loadVideo(from: URL(fileURLWithPath: fm.currentDirectoryPath)
                    .appendingPathComponent("MacDiary/Keyboard/Aurora.mp4"))
                pump(0.65)
                try snapshot("keyboard-cinema")
                keyboard.showPreview()
                pump()
                precondition(keyboard.preview?.isVisible == true)
                keyboard.video.pause()
                keyboard.video.seek(to: 0.4)
                pump()
                precondition(abs(keyboard.video.progress - 0.4) < 0.05)
                keyboard.changeMode(.statistics)
                precondition(!keyboard.video.isPlaying && keyboard.preview?.isVisible == false)
                prefs.set(true, forKey: "keyboard.mouse")
                prefs.set("alphabetical", forKey: "keyboard.layout")
                window.setContentSize(.init(width: 866, height: 585))
                window.appearance = NSAppearance(named: .darkAqua)
                waitForPage("键盘日记") { keyboard.setSource(.history) }
                pump(0.24)
                try snapshot("keyboard-compact")
                keyboard.changeMode(.cinema)
                pump(0.24)
                try snapshot("cinema-compact")
                window.setContentSize(.init(width: 1160, height: 812))
                window.appearance = NSAppearance(named: .aqua)
                prefs.removeObject(forKey: "keyboard.mouse")
                prefs.removeObject(forKey: "keyboard.layout")
                keyboard.changeMode(.statistics)
                waitForPage("键盘日记") { keyboard.setSource(.combined) }
                precondition(keyboard.showsSummary && !dashboard.report.rows.isEmpty && button("键位明细") != nil)
                // Insert an older local history than any native sample. Block the
                // read queue beyond the loading indicator's threshold and make
                // sure the same keyboard stays mounted during and after refresh.
                let earliest = cal.date(byAdding: .year, value: -1, to: firstDay)!
                let original = keyboard.pane!
                let oldCounts = keyboard.summary
                try store.database.insertInputs(keyPresses: [
                    KeyPressRecord(timestamp: earliest, keyCode: 12, key: "Q", applicationName: "Archive", bundleIdentifier: nil)
                ], mouseClicks: [
                    MouseClickRecord(timestamp: earliest, button: .right, applicationName: "Archive", bundleIdentifier: nil)
                ])
                let barrier = DispatchSemaphore(value: 0)
                _ = recorder.read({ _ in _ = barrier.wait(timeout: .now() + 4) }) { _ in }
                waitForPage("键盘日记") {
                    dashboard.select(.all)
                    pump(0.5)
                    precondition(keyboard.loadingStatistics && original.window === window && keyboard.pane === original)
                    precondition(keyboard.summary == oldCounts)
                    barrier.signal()
                }
                precondition(!keyboard.loadingStatistics && keyboard.pane === original && original.window === window)
                precondition(dashboard.report.rows.first?.date == earliest && keyboard.summary.keys["12"] == 1)
                precondition(contains(dashboard.stack.arrangedSubviews[0], title: Fmt.date(earliest, "yyyy 年 M 月 d 日")))
                try snapshot("keyboard-all")
                let heading = dashboard.stack.arrangedSubviews.first
                for _ in 0..<12 { dashboard.update() }
                pump(0.1)
                precondition(dashboard.stack.arrangedSubviews.first === heading && keyboard.pane === original)
                dashboard.scroll.contentView.scroll(to: NSPoint(x: 0, y: 120))
                let position = dashboard.scroll.contentView.bounds.origin
                for _ in 0..<6 {
                    waitForPage("键盘日记") { dashboard.reload() }
                    precondition(keyboard.pane === original && original.window === window && dashboard.scroll.contentView.bounds.origin == position)
                }
                keyboard.selectApp("Archive")
                precondition(keyboard.summary == KeyboardSummary(keys: ["12": 1], right: 1))
                keyboard.selectApp(nil)
                waitForPage("键盘日记") { keyboard.setSource(.diary) }
                precondition(dashboard.report.rows.first?.date == firstDay && keyboard.summary.keys["12"] == nil)
                waitForPage("键盘日记") { keyboard.setSource(.history) }
                precondition(keyboard.summary.keys.values.reduce(0, +) == 11)
                let trend = descendants(Trend.self, in: dashboard.page).first!
                waitForPage("键盘日记") { trend.selected?(earliest) }
                precondition(dashboard.period == .custom && keyboard.summary.keys == ["12": 1])
                waitForPage("键盘日记") {
                    dashboard.select(.all)
                    keyboard.setSource(.combined)
                    keyboard.setSource(.history)
                }
                precondition(keyboard.summary.keys.values.reduce(0, +) == 11)
                waitForPage("键盘日记") { keyboard.setSource(.combined) }
                waitForPage("键盘日记") { dashboard.select(.today) }
                precondition(keyboard.pane === original && keyboard.summary == oldCounts)
                print("PASS  keyboard all-time header / delayed read / repeated refresh / attached keyboard / scroll position")
                print("PASS  keyboard modes / app filter / playback / floating window / compact cinema")
            case .memory: try checkDetail(.swap)
            case .performance: try checkDetail(.sensors)
            case .battery: try checkDetail(.charging)
            case .apps:
                precondition(!dashboard.showSystem && button("选择文件夹…") == nil)
                try checkDetail(.folder)
            case .settings:
                let pairs = descendants(CardPair.self, in: dashboard.page)
                precondition(pairs.count == 2 && pairs.allSatisfy(\.isSideBySide))
                precondition(pairs.allSatisfy { $0.subviews.allSatisfy { $0.frame.minY == 0 } })
                precondition(descendants(NSBox.self, in: shell.sidebar.view).contains { $0.boxType == .separator })
                window.setContentSize(.init(width: 952, height: 812))
                pump()
                precondition(pairs.allSatisfy(\.isSideBySide))
                try snapshot("settings-medium")
                window.setContentSize(.init(width: 866, height: 585))
                pump()
                precondition(pairs.allSatisfy { !$0.isSideBySide })
                window.setContentSize(.init(width: 1160, height: 812))
                pump()
                precondition(pairs.allSatisfy(\.isSideBySide))
                let original = recorder.preferences
                let icons = descendants(NSSegmentedControl.self, in: dashboard.page).first {
                    $0.accessibilityLabel() == "菜单栏图标"
                }!
                let statusButton = delegate.status!.button!
                let rotor = statusButton.subviews.flatMap { $0.layer?.sublayers ?? [] }.first {
                    $0.animation(forKey: "spin") != nil
                }!
                let iconView = statusButton.subviews.compactMap { $0 as? StatusIconView }.first!
                let fixed = iconView.layer!.sublayers!.first { $0 !== rotor && $0.mask != nil }!
                let oldSpeed = rotor.speed
                for cpu: Double in [100, 35, 99, 0, 100] {
                    let before = rotor.convertTime(CACurrentMediaTime(), from: nil)
                    let period = original.statusIcon.rotationPeriod(cpu: cpu)
                    iconView.rotate(period: period)
                    let now = CACurrentMediaTime()
                    let after = rotor.convertTime(now, from: nil)
                    precondition(after >= before && after - before < 0.05)
                    let step = rotor.convertTime(now + 1.0 / 30, from: nil) - after
                    precondition(abs(step - 1 / (30 * period)) < 0.0001)
                }
                iconView.rotate(period: 1 / Double(oldSpeed))
                let previousImage = statusButton.image
                precondition(icons.trackingMode == .selectOne && icons.segmentCount == StatusIcon.allCases.count)
                precondition(icons.selectedSegment == StatusIcon.allCases.firstIndex(of: original.statusIcon))
                for (index, icon) in StatusIcon.allCases.enumerated() {
                    precondition(icons.image(forSegment: index)?.isTemplate == true)
                    precondition(icons.toolTip(forSegment: index) == icon.title)
                    let oldMask = rotor.mask?.contents as AnyObject?
                    icons.selectedSegment = index
                    icons.sendAction(icons.action, to: icons.target)
                    precondition(Preferences(prefs).statusIcon == icon && recorder.preferences.statusMetric == .network)
                    let newMask = rotor.mask?.contents as AnyObject?
                    precondition(newMask != nil && newMask !== oldMask)
                    precondition(fixed.position == rotor.position && fixed.bounds == rotor.bounds)
                    precondition((fixed.animationKeys() ?? []).isEmpty && CATransform3DIsIdentity(fixed.transform))
                    checkCenteredMask(fixed.mask!.contents as! CGImage)
                    if icon == .gear { checkCenteredMask(rotor.mask!.contents as! CGImage) }
                    precondition(rotor.animation(forKey: "spin") != nil && statusButton.image === previousImage)
                }
                let oldAppearance = statusButton.appearance
                for (mode, color) in [(NSAppearance.Name.aqua, NSColor.black), (.darkAqua, .white)] {
                    statusButton.appearance = NSAppearance(named: mode)
                    pump()
                    precondition(fixed.backgroundColor == color.cgColor && rotor.backgroundColor == color.cgColor)
                    precondition(statusButton.contentTintColor == nil)
                }
                statusButton.appearance = oldAppearance
                print("PASS  status icon switching / centered stationary masks / monochrome appearance / continuous rotation")
                func metricPicker() -> Choice {
                    descendants(Choice.self, in: dashboard.page).first { $0.accessibilityLabel() == "菜单栏显示" }!
                }
                let picker = metricPicker()
                precondition(picker.titleOfSelectedItem == "网速")
                picker.selectItem(withTitle: "已用内存")
                picker.sendAction(picker.action, to: picker.target)
                precondition(panel.metrics[.memory]?.state == .on)
                precondition(Preferences(prefs).statusMetric == .memory)
                var disabled = recorder.preferences
                disabled.enabled.remove(.memory)
                recorder.update(disabled)
                dashboard.render()
                precondition(delegate.status?.button?.image == nil)
                precondition(panel.metrics[.memory]?.isEnabled == false)
                precondition(metricPicker().selectedItem?.isEnabled == false)
                disabled.enabled.insert(.memory)
                recorder.update(disabled)
                precondition(delegate.status?.button?.image != nil)
                panel.metrics[.network]!.performClick(nil)
                precondition(metricPicker().titleOfSelectedItem == "网速")
                print("PASS  menu bar and settings selection sync / disabled module and recovery")
                var enabled = original
                enabled.enabled.insert(.keyboard)
                recorder.update(enabled)
                dashboard.render()
                window.setContentSize(.init(width: 1002, height: 812))
                pump()
                precondition(button("输入监控设置…")?.isHidden == false)
                try snapshot("settings-keyboard")
                recorder.update(original)
                dashboard.render()
                window.setContentSize(.init(width: 1160, height: 812))
                precondition(button("清除所选日期…") == nil && button("保存名单") == nil)
                func frequency() -> NSSegmentedControl {
                    descendants(NSSegmentedControl.self, in: dashboard.page).first {
                        $0.segmentCount == 3 && $0.label(forSegment: 1) == "标准"
                    }!
                }
                precondition(frequency().selectedSegment == 1)
                for index in [2, 0, 1] {
                    let control = frequency()
                    let level = SamplingLevel.allCases[index]
                    precondition(control.label(forSegment: index) == level.title)
                    control.selectedSegment = index
                    control.sendAction(control.action, to: control.target)
                    precondition(Preferences(prefs).samplingLevel == level && frequency().selectedSegment == index)
                    pump()
                    let help = descendants(ActionButton.self, in: dashboard.page).first { $0.toolTip == "如何选择采样频率" }!
                    let options = frequency()
                    precondition(help.superview === options.superview && help.frame.minX >= options.frame.maxX)
                    help.performClick(nil)
                    pump(0.3)
                    let popover = app.windows.first {
                        $0.isVisible && $0.contentView.map { contains($0, title: "如何选择采样频率") } == true
                    }
                    guard let content = popover?.contentView else { preconditionFailure("未显示采样频率说明") }
                    for count in [12, 60, 240] {
                        precondition(contains(content, title: "每小时 \(count) 次"))
                    }
                    for value in ["0.010%", "0.037%", "0.117%", "−72%", "−71%", "+219%", "+66%"] {
                        precondition(contains(content, title: value))
                    }
                    precondition(contains(content, title: "增减幅度相对标准档"))
                    let current = descendants(NSTextField.self, in: content).filter {
                        $0.accessibilityLabel()?.contains("当前选中") == true
                    }
                    precondition(current.count == 1 && current[0].stringValue.hasPrefix(level.title))
                    // The system popover material is composited outside the view hierarchy.
                    // Give the exported test image a light backing for its dark text.
                    let backdrop = NSBox(frame: content.bounds)
                    backdrop.boxType = .custom
                    backdrop.borderWidth = 0
                    backdrop.fillColor = .windowBackgroundColor
                    content.addSubview(backdrop, positioned: .below, relativeTo: nil)
                    try Writer.png(content).write(to: out.appendingPathComponent("sampling-\(level.rawValue).png"))
                    backdrop.removeFromSuperview()
                    help.performClick(nil)
                    pump()
                }
                try checkDetail(.data)
                try checkDetail(.rules)
            case .compare: try checkDetail(.comparison)
            case .network:
                let choice = descendants(Choice.self, in: dashboard.page).first { $0.itemTitles.contains("错误与丢包") }!
                choice.selectItem(withTitle: "错误与丢包")
                choice.sendAction(choice.action, to: choice.target)
                precondition(dashboard.interfaceErrors)
                try snapshot("interface-errors")
            case .events:
                let filters = descendants(NSSegmentedControl.self, in: dashboard.page).first!
                filters.selectedSegment = 1
                filters.sendAction(filters.action, to: filters.target)
                precondition(contains(dashboard.page, title: "没有需要关注"))
                let sample = Frame(machine: "local", date: now, origin: .event,
                                   event: DiaryEvent("内存压力升高", "偏高", warning: true))
                dashboard.report.events.insert(sample, at: 0)
                dashboard.render()
                precondition(contains(dashboard.page, title: "内存压力升高") && !contains(dashboard.page, title: "测试事件"))
                try snapshot("warnings")
                let activity = descendants(NSSegmentedControl.self, in: dashboard.page).first!
                activity.selectedSegment = 3
                waitForPage("事件日记") { activity.sendAction(activity.action, to: activity.target) }
                precondition(contains(dashboard.page, title: "随采样保存"))
                try snapshot("activity")
            default: break
            }
            if section == .disks {
                button("详情")!.performClick(nil)
                pump()
                precondition(dashboard.driveID == "test")
                try snapshot("drive-detail")
                let trends = descendants(Choice.self, in: dashboard.page).first { $0.itemTitles.contains("剩余寿命") }!
                trends.selectItem(withTitle: "剩余寿命")
                trends.sendAction(trends.action, to: trends.target)
                precondition(descendants(Trend.self, in: dashboard.page).first?.series.first?.metric == .health)
                button("整机")!.performClick(nil)
                precondition(dashboard.driveID == nil)
            }
            if section == .apps {
                let help = descendants(ActionButton.self, in: dashboard.page).first { $0.toolTip == "统计说明" }!
                help.performClick(nil)
                pump(0.3)
                let popover = app.windows.first { window in
                    guard window.isVisible, let content = window.contentView else { return false }
                    return contains(content, title: "PowerLog")
                }
                guard let content = popover?.contentView else { preconditionFailure("统计说明未打开") }
                precondition(content.bounds.width >= 280 && content.bounds.height > 60)
                help.performClick(nil)
                pump()
                for group in [AppColumns.storage, .resources, .all, .usage] {
                    let selector = descendants(NSSegmentedControl.self, in: dashboard.page).first!
                    selector.selectedSegment = group.rawValue
                    selector.sendAction(selector.action, to: selector.target)
                    pump()
                    let table = descendants(DiaryTable.self, in: dashboard.page).first!.documentView as! NSTableView
                    let columns = table.tableColumns.map(\.title)
                    precondition(dashboard.appColumns == group && group.metrics.contains(dashboard.appSort))
                    precondition(columns.contains("写入占比") == group.metrics.contains(.write))
                    precondition(group.metrics.allSatisfy { columns.contains($0.title) })
                    try snapshot("apps-\(group)")
                }
                dashboard.appFilter = "no-matching-app"
                dashboard.render()
                precondition(contains(dashboard.page, title: "未找到匹配"))
                dashboard.appFilter = ""
                dashboard.appName = "Codex"
                dashboard.render()
                pump()
                try snapshot("app-detail")
            }
        }
        dashboard.year = firstDay
        waitForPage("年度报告") { shell.navigate(.year) }
        precondition(contains(dashboard.page, title: "周一"))
        try snapshot("year-weekdays")
        waitForPage("应用日记") { button("Codex")!.performClick(nil) }
        precondition(dashboard.appName == "Codex" && dashboard.range.start == firstDay)
        precondition(dashboard.report.days.count == 120 && contains(dashboard.page, title: "相关进程"))
        precondition(descendants(Trend.self, in: dashboard.page).first?.dates.count == 120)
        button("应用列表")!.performClick(nil)
        precondition(dashboard.appName == nil && button("文件夹活动") != nil)
        waitForPage("应用日记") { dashboard.showApplication("Editor") }
        precondition(dashboard.report.total.apps.values.allSatisfy { $0.name == "Editor" })
        precondition(contains(dashboard.page, title: "相关进程") && dashboard.report.groups["Codex"] != nil)
        button("应用列表")!.performClick(nil)
        dashboard.year = now
        dashboard.comparison = cal.date(byAdding: .day, value: 60, to: firstDay)!
        dashboard.from = firstDay
        dashboard.to = cal.date(byAdding: .day, value: 119, to: firstDay)!
        waitForPage("关联分析") {
            shell.navigate(.compare)
            dashboard.select(.custom)
        }
        precondition(contains(dashboard.page, title: "+100.0%"))
        precondition(descendants(DiaryTable.self, in: dashboard.page).isEmpty)
        try snapshot("compare-changes")
        let navigation = descendants(NSTableView.self, in: shell.sidebar.view).first!
        precondition(navigation.style == .sourceList && navigation.rowSizeStyle == .default)
        let regularRowHeight = navigation.rect(ofRow: 0).height
        window.setContentSize(.init(width: 866, height: 585))
        try snapshot("compact-changes")
        dashboard.from = now
        dashboard.to = now
        waitForPage("概览") {
            shell.navigate(.overview)
            dashboard.select(.today)
        }
        let today = dashboard.report
        var sparse = Frame(machine: "local", date: now)
        sparse.stats[.awake] = 0
        sparse.stats[.active] = 0
        sparse.stats[.cpu] = 0
        sparse.stats[.up] = 500
        sparse.stats[.write] = 2500
        dashboard.report = Report([sparse])
        dashboard.render()
        precondition(descendants(RatioRing.self, in: dashboard.page).isEmpty)
        precondition(descendants(Sparkline.self, in: dashboard.page).isEmpty)
        precondition(descendants(Trend.self, in: dashboard.page).isEmpty)
        try snapshot("single-sample")
        let names = ["App with a very long localized name", "示例设计工具与图像处理应用", "Mail", "Safari", "Calendar"]
        for (i, name) in names.enumerated() {
            var app = AppUsage(name: name, process: name, system: false)
            app.stats[.foreground] = Double(5 - i) * 1_000_000
            sparse.include(app)
        }
        sparse.stats[.awake] = 15_000_000
        sparse.stats[.active] = 13_000_000
        sparse.stats[.clicks] = 234_567
        sparse.stats[.keys] = 1_234_567
        let warning = Frame(machine: "local", date: now, origin: .event,
                            event: DiaryEvent("硬盘温度偏高", "示例硬盘", warning: true))
        dashboard.report = Report([sparse, warning])
        dashboard.render()
        precondition(button("查看事件") != nil)
        try snapshot("compact-long")
        let longest = Metric.foreground.format(5_000_000)
        let amount = descendants(NSTextField.self, in: dashboard.page).first { $0.stringValue == longest }!
        precondition(amount.bounds.width >= amount.intrinsicContentSize.width)
        dashboard.report = today
        dashboard.render()
        waitForPage("应用日记") { button("Codex")!.performClick(nil) }
        precondition(dashboard.appName == "Codex")
        button("应用列表")!.performClick(nil)
        precondition(dashboard.appName == nil)
        dashboard.report = Report([sparse])
        dashboard.render()
        try snapshot("compact-long-apps")
        dashboard.showSystem = false
        for section in [Section.apps, .settings, .compare, .replay, .memory, .year] {
            waitForPage(section.title) { shell.navigate(section) }
            pump()
            try snapshot("compact-\(section)")
            for list in descendants(DiaryTable.self, in: dashboard.page) {
                let table = list.documentView as! NSTableView
                precondition(table.bounds.width <= list.contentSize.width + 1, "表格超出可视宽度 \(section)")
            }
        }
        waitForPage("区间概览") {
            shell.navigate(.overview)
            dashboard.select(.custom)
        }
        try Writer.png(window.contentView!.superview!).write(to: out.appendingPathComponent("small.png"))
        precondition(navigation.rect(ofRow: 0).height == regularRowHeight)
        let list = navigation.enclosingScrollView!
        let last = navigation.numberOfRows - 1
        let lastRow = navigation.rect(ofRow: last)
        // Small system sidebar icons may fit even at the app's minimum window height.
        let minimumSize = window.minSize
        if lastRow.maxY <= navigation.visibleRect.maxY {
            window.minSize = .zero
            window.setContentSize(.init(width: 866, height: 400))
            pump()
        }
        precondition(navigation.visibleRect.minY == 0 && lastRow.maxY > navigation.visibleRect.maxY)
        let contentOffset = dashboard.scroll.contentView.bounds.origin
        let separator = shell.sidebar.view.subviews.compactMap { $0 as? NSBox }.first { $0.boxType == .separator }!
        let footerEdge = separator.frame
        let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -600, wheel2: 0, wheel3: 0)!
        list.scrollWheel(with: NSEvent(cgEvent: wheel)!)
        pump()
        precondition(navigation.visibleRect.minY > 0 && lastRow.maxY <= navigation.visibleRect.maxY + 1)
        precondition(separator.frame == footerEdge && dashboard.scroll.contentView.bounds.origin == contentOffset)
        precondition(dashboard.section == .overview && navigation.selectedRow == 0)
        waitForPage("关联分析") { navigation.selectRowIndexes(IndexSet(integer: last), byExtendingSelection: false) }
        waitForPage("区间概览") { shell.navigate(.overview) }
        precondition(navigation.selectedRow == 0 && navigation.visibleRect.minY == 0)
        if window.minSize != minimumSize {
            window.minSize = minimumSize
            window.setContentSize(.init(width: 866, height: 585))
            pump()
        }
        try Writer.png(dashboard.page).write(to: out.appendingPathComponent("page.png"))
        button("自定义")!.performClick(nil)
        precondition(!dashboard.showsReport && descendants(Trend.self, in: dashboard.page).isEmpty)
        precondition(window.toolbar?.items.contains { $0.view === shell.dates } == false)
        try snapshot("customise")
        window.appearance = NSAppearance(named: .darkAqua)
        button("完成")!.performClick(nil)
        precondition(dashboard.showsReport && window.toolbar?.items.contains { $0.view === shell.dates } == true)
        try snapshot("dark-overview")
        waitForPage("硬盘日记") { shell.navigate(.disks) }
        try Writer.png(window.contentView!.superview!).write(to: out.appendingPathComponent("dark.png"))
        try snapshot("dark-page")
        let day = cal.startOfDay(for: cal.date(byAdding: .day, value: -2, to: now)!)
        let afternoon = cal.date(bySettingHour: 16, minute: 30, second: 51, of: day)!
        try db.save([sample(afternoon)])
        waitForPage("时间回溯") { dashboard.review(at: afternoon.addingTimeInterval(-10)) }
        pump()
        let single = dashboard.player!
        precondition(descendants(NSSlider.self, in: single).isEmpty && contains(single, title: "仅有一条记录"))
        precondition(single.source.stringValue.contains("定位 16:30:41"))
        button("沉浸回放")!.performClick(nil)
        pump()
        try snapshot("immersive-compact-dark")
        precondition(dashboard.page.bounds.height <= dashboard.view.safeAreaLayoutGuide.frame.height + 1)
        button("退出沉浸")!.performClick(nil)
        pump()
        try snapshot("replay-afternoon")
        waitForPage("键盘日记") {
            shell.navigate(.keyboard)
            dashboard.select(.yesterday)
        }
        precondition(contains(dashboard.page, title: "暂无记录"))
        try snapshot("empty")
        waitForPage("硬盘日记") { shell.navigate(.disks) }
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
        let statusButton = delegate.status!.button!
        statusButton.performClick(nil)
        pump(0.5)
        let settings = commands.first { $0.title == "设置…" }!
        settings.performClick(nil)
        pump(0.5)
        precondition(dashboard.section == .settings && panel.view.window?.isVisible != true)
        statusButton.performClick(nil)
        pump(0.5)
        precondition(panel.view.window?.isVisible == true && commands.allSatisfy { $0.state == .off })
        precondition(panel.metrics.values.filter { $0.state == .on }.count == 1)
        precondition(panel.icons.values.filter { $0.state == .on }.count == 1)
        let outside = NSEvent.mouseEvent(with: .otherMouseDown, location: .init(x: 20, y: 20),
                                         modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                         clickCount: 1, pressure: 1)!
        NSApp.sendEvent(outside)
        pump(0.5)
        precondition(panel.view.window?.isVisible != true && spinningIcons().isEmpty)
        print("PASS  momentary panel commands / outside click after reopening")
        window.close()
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        print("PASS  menu bar / scrolling sidebar / all pages / secondary navigation / missing data / filters / adaptive cards / replay / immersion / PNG / close / reopen")
    }

    // Check the pixels as well as the layer anchor. An off-centre drawing
    // wobbles even when its layer is rotating around the correct point.
    private static func checkCenteredMask(_ image: CGImage) {
        let n = image.width
        precondition(n == image.height)
        let c = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n,
                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        let rect = CGRect(x: 0, y: 0, width: n, height: n)
        c.setFillColor(gray: 1, alpha: 1)
        c.fill(rect)
        c.draw(image, in: rect)
        let pixels = c.data!.assumingMemoryBound(to: UInt8.self)
        var mass = 0.0, x = 0.0, y = 0.0
        for i in 0..<(n * n) {
            let weight = Double(255 - pixels[i])
            mass += weight
            x += weight * (Double(i % n) + 0.5)
            y += weight * (Double(i / n) + 0.5)
        }
        let center = Double(n) / 2
        precondition(mass > 0 && hypot(x / mass - center, y / mass - center) < 0.05)
    }

    // Read only this process's assertions. Other apps can keep the same Mac awake.
    private static func checkSleepAssertions(enabled: Bool, away: Bool = false) {
        var info: Unmanaged<CFDictionary>?
        let result = IOPMCopyAssertionsByProcess(&info)
        precondition(result == kIOReturnSuccess)
        let map = info?.takeRetainedValue() as? [Int: [[String: Any]]]
        let assertions = map?[Int(getpid())] ?? []
        let types = assertions.compactMap { $0[kIOPMAssertionTypeKey] as? String }
        for type in [kIOPMAssertPreventUserIdleSystemSleep, kIOPMAssertPreventUserIdleDisplaySleep, "UserIsActive"] {
            let expected = enabled && (!away || type == kIOPMAssertPreventUserIdleSystemSleep)
            precondition(types.filter { $0 == type }.count == (expected ? 1 : 0), "Unexpected assertions: \(types)")
        }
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
        prefs.removeObject(forKey: "seenWindow")
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        precondition(delegate.main?.window?.isVisible == true && prefs.bool(forKey: "seenWindow"))
        pump(3)
        let button = delegate.status!.button!
        let rotor = button.subviews.flatMap { $0.layer?.sublayers ?? [] }.first { $0.animation(forKey: "spin") != nil }
        precondition(rotor?.anchorPoint == CGPoint(x: 0.5, y: 0.5))
        precondition(button.toolTip?.contains("CPU ") == false && button.toolTip?.contains("上传 ") == true
            && button.toolTip?.contains("下载 ") == true)
        let width = button.frame.width
        let frame = button.frame
        let points = [NSPoint(x: frame.minX + 16, y: frame.midY),
                      NSPoint(x: frame.maxX - 16, y: frame.midY + 5),
                      NSPoint(x: frame.maxX - 16, y: frame.midY - 5)]
        for point in points {
            let target = button.hitTest(point)
            precondition(target === button)
            (target as? NSButton)?.performClick(nil)
            pump(1.3)
            precondition(delegate.panel?.view.window?.isVisible == true)
            button.performClick(nil)
            pump(1.3)
            precondition(delegate.panel?.view.window?.isVisible != true)
        }
        button.performClick(nil)
        pump(1.3)
        let panel = delegate.panel!
        panel.metrics[.network]!.performClick(nil)
        precondition(panel.metrics[.network]?.state == .on)
        let sleepItem = panel.sleep
        let recordFrame = panel.recording.convert(panel.recording.bounds, to: panel.view)
        let sleepFrame = sleepItem.convert(sleepItem.bounds, to: panel.view)
        precondition(recordFrame.maxX < sleepFrame.minX && recordFrame.midY == sleepFrame.midY)
        func statusTextLayout(_ button: PanelButton) -> (NSRect, CGFloat) {
            panel.view.layoutSubtreeIfNeeded()
            let label = button.subviews.compactMap { $0 as? NSTextField }.first!
            precondition(label.stringValue == button.title)
            return (label.convert(label.bounds, to: panel.view), label.font!.pointSize)
        }
        let recordingLayout = statusTextLayout(panel.recording)
        let sleepLayout = statusTextLayout(sleepItem)
        precondition(panel.recording.title == "记录中" && panel.recording.state == .on)
        precondition(sleepItem.isEnabled && sleepItem.state == .off && sleepItem.title == "可自动休眠")
        precondition(sleepItem.toolTip?.contains("锁屏") == true)
        checkSleepAssertions(enabled: false)
        sleepItem.performClick(nil)
        precondition(sleepItem.state == .on && sleepItem.title == "已阻止休眠" && !recorder.paused)
        checkSleepAssertions(enabled: true)
        precondition(statusTextLayout(sleepItem) == sleepLayout)
        sleepItem.performClick(nil)
        precondition(sleepItem.state == .off)
        checkSleepAssertions(enabled: false)
        for icon in StatusIcon.allCases {
            panel.icons[icon]!.performClick(nil)
            precondition(panel.icons[icon]?.state == .on && Preferences(prefs).statusIcon == icon)
        }
        print("PASS  spinning icon / shared status panel / icon picker")
        for metric in [StatusMetric.cpu, .memory, .storage, .icon, .network] {
            panel.metrics[metric]!.performClick(nil)
            pump(metric == .cpu || metric == .network ? 1.5 : 0.4)
            precondition(panel.metrics.filter { $0.value.state == .on }.map(\.key) == [metric])
            precondition(Preferences(prefs).statusMetric == metric)
            let text = button.toolTip ?? ""
            precondition(text.contains("上传 ") == (metric == .network))
            precondition(text.contains("下载 ") == (metric == .network))
            precondition((button.image == nil) == (metric == .icon))
            for item in [StatusMetric.cpu, .memory, .storage] {
                precondition(text.contains(item.title) == (metric == item))
                precondition(!text.contains(item.title + " —"))
            }
            if metric == .cpu { precondition(text.contains("%")) }
        }
        print("PASS  live CPU / memory / startup disk / icon / network selection")
        recorder.sample()
        pump(2)
        precondition(button.frame.width == width && panel.view.window?.isVisible == true)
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
        // Local notifications exercise the real observers without changing system power or login state.
        let center = NSWorkspace.shared.notificationCenter
        sleepItem.performClick(nil)
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
                     NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            center.post(name: name, object: nil)
            let active = name == NSWorkspace.sessionDidBecomeActiveNotification
            precondition((rotor?.animation(forKey: "spin") != nil) == active)
            checkSleepAssertions(enabled: true, away: !active)
        }
        panel.recording.performClick(nil)
        pump(0.5)
        precondition(sleepItem.state == .on)
        checkSleepAssertions(enabled: true)
        precondition(recorder.paused && rotor?.animation(forKey: "spin") == nil)
        precondition(button.toolTip?.contains("已暂停记录") == true && panel.recording.state == .off && panel.recording.title == "已暂停")
        precondition(statusTextLayout(panel.recording) == recordingLayout && statusTextLayout(sleepItem) == sleepLayout)
        panel.recording.performClick(nil)
        precondition(panel.recording.title == "记录中" && panel.recording.state == .on)
        precondition(statusTextLayout(panel.recording) == recordingLayout)
        precondition(button.toolTip?.contains("上传 —") == true)
        pump(1.5)
        precondition(!recorder.paused && rotor?.animation(forKey: "spin") != nil && button.frame.width == width)
        precondition(button.toolTip?.contains("下载 ") == true && button.toolTip?.contains("上传 —") == false)
        shell.close()
        precondition(sleepItem.state == .on)
        checkSleepAssertions(enabled: true)
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        precondition(sleepItem.state == .off)
        checkSleepAssertions(enabled: false)
        for enabled in [true, false] {
            let next = Application(recorder: Recorder(defaults: UserDefaults(suiteName: domain)!, testMode: true))
            next.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
            pump(0.5)
            next.status!.button!.performClick(nil)
            pump(0.5)
            let restored = next.panel!.sleep
            precondition(restored.state == (enabled ? .on : .off))
            precondition(restored.title == (enabled ? "已阻止休眠" : "可自动休眠"))
            checkSleepAssertions(enabled: enabled)
            if enabled { restored.performClick(nil) }
            precondition(restored.state == .off)
            checkSleepAssertions(enabled: false)
            next.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        }
        print("PASS  system, display and user activity assertions / toggle / away / pause / close / quit / relaunch")
        precondition(rotor?.animation(forKey: "spin") == nil)
        let frames = try db.load(Period.today.interval())
        precondition(frames.count > 2 && frames.allSatisfy { $0.keys.isEmpty && $0.stats[.clicks] == nil })
        let titles = Set(frames.compactMap { $0.event?.title })
        precondition(titles.isSuperset(of: ["屏幕休眠", "屏幕唤醒", "会话转为非活跃", "会话恢复活跃"]))
        print("PASS  live sampling / app lifecycle / pause and resume / disabled input modules / injected screen and session notifications")
    }

    @MainActor static func main() throws {
        defer {
            prefs.removePersistentDomain(forName: domain)
            try? fm.removeItem(at: temp)
        }
        if let index = CommandLine.arguments.firstIndex(of: "--sampling") {
            guard index + 1 < CommandLine.arguments.count,
                let level = SamplingLevel(rawValue: CommandLine.arguments[index + 1])
            else { throw DiaryError("请指定 low、standard 或 high。") }
            try samplingCost(level)
            return
        }
        if CommandLine.arguments.contains("--telemetry") {
            try telemetry()
            return
        }
        if CommandLine.arguments.contains("--keyboard-load") {
            try keyboardLoad()
            return
        }
        try core()
        try keyboardChecks()
        if CommandLine.arguments.contains("--keyboard-media") { try keyboardMedia() }
        try storageChecks()
        try coverage()
        try reportChecks()
        try concurrentRead()
        if CommandLine.arguments.contains("--performance") { try performance() }
        if CommandLine.arguments.contains("--live") { try live() }
        if let index = CommandLine.arguments.firstIndex(of: "--ui") {
            let folder = URL(fileURLWithPath: CommandLine.arguments[index + 1], isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try gui(folder)
        }
    }
}
