import AppKit
import UserNotifications

final class Recorder {
    let defaults: UserDefaults
    let machine: String
    private(set) var preferences: Preferences
    private(set) var paused = false
    private(set) var latest: Frame?
    private(set) var warning: DiaryEvent?
    private(set) var failure: String?
    private(set) var importing = false
    var changed: (() -> Void)?
    var keyboardAvailable: Bool { counter.keyboardAvailable }
    var folder: URL { defaults.url(forKey: "storage") ?? DiaryStore.defaultFolder }

    private let counter = ActivityCounter()
    private let connections = DeviceWatch()
    private let queue = DispatchQueue(label: "MacDiary.recorder", qos: .utility)
    private var store: DiaryStore?
    private var sensors = Sensors()
    private var alerts = Alerts()
    private var timer: Timer?
    private var observers = [NSObjectProtocol]()
    private var sleeping = false
    private var locked = false
    private var sampling = false
    private var lastRollup = Date.distantPast
    private let testMode: Bool
    private let started = Date()

    init(defaults: UserDefaults = .standard, testMode: Bool = false) {
        self.defaults = defaults
        self.testMode = testMode
        preferences = Preferences(defaults)
        machine = Preferences.identity(defaults)
    }

    func start() {
        let folder = self.folder
        let custom = defaults.url(forKey: "storage") != nil
        let prefs = preferences
        let name = Host.current().localizedName ?? "Mac"
        queue.async {
            do {
                let store = try DiaryStore(folder: folder, create: !custom)
                self.store = store
                try store.register(self.machine, name: name)
                try self.maintenance(store)
                try self.seed(store)
                if prefs.enabled.contains(.events), !self.testMode {
                    try self.startupEvents(store)
                }
                DispatchQueue.main.async { self.changed?() }
            } catch { self.failed(error) }
        }
        guard !testMode else { return }
        observeWorkspace()
        resume()
    }
    private func seed(_ store: DiaryStore) throws {
        let from = min(Period.week.interval().start, Period.month.interval().start)
        var frames = [Frame]()
        try store.visit(DateInterval(start: from, end: Date().addingTimeInterval(1)), machine: machine, useHours: true)
        { row in
            guard !row.drives.isEmpty else { return }
            frames.append(Frame(machine: machine, date: row.date, stats: row.stats, drives: row.drives))
        }
        alerts = Alerts()
        alerts.seed(frames)
    }
    private func maintenance(_ store: DiaryStore) throws {
        guard !Calendar.current.isDateInToday(lastRollup) else { return }
        try store.rollUp(machine: machine, before: Calendar.current.date(byAdding: .day, value: -30, to: Date())!)
        lastRollup = Date()
    }
    private func startupEvents(_ store: DiaryStore) throws {
        let boot = Int(MDBootTime())
        guard boot > 0 else { return }
        let oldBoot = defaults.integer(forKey: "lastBoot")
        if abs(boot - oldBoot) > 5 {
            let date = Date(timeIntervalSince1970: Double(boot))
            let event = Frame(
                id: "boot-\(boot)", machine: machine, date: date, origin: .event, event: DiaryEvent("系统启动"))
            var records = [event]
            if oldBoot > 0, defaults.bool(forKey: "running") {
                records.append(
                    Frame(
                        machine: machine, date: date, origin: .event,
                        event: DiaryEvent("疑似异常重启", "上次记录未正常结束，原因待确认。", warning: true)))
            }
            let history = HistoryImporter(machine: machine, cutoff: date, enabled: [.events])
            records += history.panicEvents().filter { $0.date.timeIntervalSince1970 >= Double(oldBoot) && oldBoot > 0 }
            try store.save(records)
            defaults.set(boot, forKey: "lastBoot")
        }
        defaults.set(true, forKey: "running")
    }
    private func observeWorkspace() {
        let center = NSWorkspace.shared.notificationCenter
        func observe(_ name: Notification.Name, handler: @escaping (Notification) -> Void) {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main, using: handler))
        }
        observe(NSWorkspace.didActivateApplicationNotification) { [weak self] note in
            self?.counter.switchApp(
                note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, launch: false)
        }
        observe(NSWorkspace.didLaunchApplicationNotification) { [weak self] note in
            self?.counter.switchApp(
                note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, launch: true)
        }
        observe(NSWorkspace.willSleepNotification) { [weak self] _ in
            guard let self else { return }
            self.sample(force: true)
            self.sleeping = true
            self.counter.setAway(true)
            self.event("电脑休眠")
        }
        observe(NSWorkspace.didWakeNotification) { [weak self] _ in
            guard let self else { return }
            self.sleeping = false
            self.counter.setAway(self.locked)
            self.event("电脑唤醒")
            self.resetSensors()
            self.sample(force: true)
        }
        observe(NSWorkspace.screensDidSleepNotification) { [weak self] _ in self?.screen(true) }
        observe(NSWorkspace.screensDidWakeNotification) { [weak self] _ in self?.screen(false) }
        observe(NSWorkspace.sessionDidResignActiveNotification) { [weak self] _ in self?.screen(true) }
        observe(NSWorkspace.sessionDidBecomeActiveNotification) { [weak self] _ in self?.screen(false) }
        observe(NSWorkspace.willPowerOffNotification) { [weak self] _ in self?.event("系统即将注销或关机") }
        observe(NSWorkspace.willUnmountNotification) { [weak self] _ in self?.connections.markUnmount() }
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            observe(name) { [weak self] _ in self?.sample() }
        }
    }
    private func screen(_ off: Bool) {
        locked = off
        counter.setAway(off || sleeping)
    }
    private func event(_ title: String) {
        guard !paused, preferences.enabled.contains(.events) else { return }
        record(DiaryEvent(title))
    }
    private func record(_ event: DiaryEvent) {
        guard !paused, preferences.enabled.contains(.events) else { return }
        if event.warning {
            warning = event
            if preferences.notifications { notify(event) }
        }
        let frame = Frame(machine: machine, date: Date(), origin: .event, event: event)
        queue.async {
            do { try self.store?.save([frame]) } catch { self.failed(error) }
        }
    }
    func acknowledge() {
        warning = nil
        changed?()
    }
    func update(_ prefs: Preferences) {
        if !paused && !testMode { sample(force: true) }
        preferences = prefs
        preferences.save()
        if !paused && !testMode { resume() }
        changed?()
    }
    func togglePause() {
        if paused {
            resume()
        } else {
            sample(force: true)
            paused = true
            timer?.invalidate()
            counter.stop()
            connections.stop()
        }
        changed?()
    }
    private func resetSensors() {
        queue.async {
            self.sensors = Sensors()
            self.alerts.resetConnections()
        }
    }
    private func resume() {
        let restarting = paused || timer != nil
        paused = false
        timer?.invalidate()
        if restarting { resetSensors() }
        connections.stop()
        if preferences.enabled.contains(.events) {
            connections.onChange = { [weak self] event in
                guard let self, !self.sleeping else { return }
                self.record(event)
                self.changed?()
                self.sample()
            }
            connections.start()
        }
        counter.start(preferences.enabled)
        counter.setAway(locked || sleeping)
        let timer = Timer(timeInterval: preferences.interval, repeats: true) { [weak self] _ in self?.sample() }
        timer.tolerance = min(5, preferences.interval * 0.1)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        sample(force: true)
    }
    func sample(force: Bool = false) {
        guard !testMode, !paused, !sleeping, force || !sampling else { return }
        sampling = true
        let pollDevices = !connections.detected
        let activity = counter.take()
        let prefs = preferences
        let now = Date()
        queue.async {
            defer { DispatchQueue.main.async { self.sampling = false } }
            guard let store = self.store else { return }
            do {
                let frame = self.sensors.read(machine: self.machine, at: now, activity: activity, prefs: prefs)
                let devices = pollDevices && prefs.enabled.contains(.events) ? Registry.thunderbolt() : []
                let events = self.alerts.evaluate(frame, devices: devices, prefs: prefs, trackConnections: pollDevices)
                let records = events.map { Frame(machine: self.machine, date: now, origin: .event, event: $0) }
                try store.save([frame] + records)
                try store.cacheCompletedHour(at: now, machine: self.machine)
                try self.maintenance(store)
                DispatchQueue.main.async {
                    self.failure = nil
                    self.latest = frame
                    for event in events where event.warning {
                        self.warning = event
                        if prefs.notifications { self.notify(event) }
                    }
                    self.changed?()
                }
            } catch { self.failed(error) }
        }
    }
    private func notify(_ event: DiaryEvent) {
        let content = UNMutableNotificationContent()
        content.title = event.title
        content.body = event.detail
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
    private func failed(_ error: Error) {
        let text = error.localizedDescription
        DispatchQueue.main.async {
            self.failure = text
            self.changed?()
        }
    }
    func work<T>(_ operation: @escaping (DiaryStore) throws -> T, then: @escaping (Result<T, Error>) -> Void) {
        queue.async {
            let result = Result<T, Error> {
                guard let store = self.store else { throw DiaryError("无法打开数据库，请检查存储位置。") }
                return try operation(store)
            }
            DispatchQueue.main.async { then(result) }
        }
    }
    func relocate(to target: URL, then: @escaping (Result<String, Error>) -> Void) {
        queue.async {
            let result = Result<String, Error> {
                let new: DiaryStore
                if let current = self.store {
                    new = try current.copy(to: target)
                } else {
                    new = try DiaryStore(folder: target)
                    try new.register(self.machine, name: Host.current().localizedName ?? "Mac")
                }
                try self.seed(new)
                self.store = new
                self.defaults.set(target, forKey: "storage")
                return "已切换到 \(new.url.path)。原数据库保留在原位置。"
            }
            DispatchQueue.main.async {
                if case .success = result {
                    self.failure = nil
                    self.sample()
                }
                then(result)
            }
        }
    }
    func clear(_ range: DateInterval, machine: String?, then: @escaping (Result<String, Error>) -> Void) {
        if !paused { sample(force: true) }
        work(
            { store in
                let n = try store.remove(range, machine: machine)
                try self.seed(store)
                return "已清除 \(n) 条记录。"
            },
            then: { result in
                if case .success = result, machine == nil || machine == self.machine {
                    self.latest = nil
                    self.warning = nil
                }
                then(result)
            })
    }
    func importHistory(then: @escaping (Result<String, Error>) -> Void) {
        guard !importing else { return }
        importing = true
        let enabled = preferences.enabled
        changed?()
        work({ try $0.firstLive(self.machine) ?? self.started }) { result in
            guard case .success(let cutoff) = result else {
                self.importing = false
                then(result.map { _ in "" })
                return
            }
            DispatchQueue.global(qos: .utility).async {
                let data = HistoryImporter(machine: self.machine, cutoff: cutoff, enabled: enabled).read()
                self.work(
                    { store -> String in
                        let count = try store.save(data.rows)
                        return (data.notes + ["新增 \(count) 条记录。已跳过重复数据。"]).joined(separator: "\n")
                    },
                    then: { result in
                        self.importing = false
                        then(result)
                        self.changed?()
                    })
            }
        }
    }
    func finish() {
        timer?.invalidate()
        for token in observers { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        if !paused && !testMode { sample(force: true) }
        counter.stop()
        connections.stop()
        queue.sync {
            if !testMode { defaults.set(false, forKey: "running") }
            store = nil
        }
    }
}
