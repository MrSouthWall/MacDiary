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
    var awayChanged: ((Bool) -> Void)?
    var keyboardAvailable: Bool { counter.keyboardAvailable }
    var unsampledInput: Values { counter.unsampledInput }
    var folder: URL { defaults.url(forKey: "storage") ?? DiaryStore.defaultFolder }

    private let counter = ActivityCounter()
    private(set) var keyboardWorkspace: KeyboardWorkspace?
    @MainActor var keyboard: KeyboardWorkspace {
        if let keyboardWorkspace { return keyboardWorkspace }
        let workspace = KeyboardWorkspace(defaults: defaults, testing: testMode)
        updateKeyboardStatus(workspace)
        workspace.store.setLiveAvailable(keyboardAvailable && !paused && !locked && !sleeping)
        workspace.requestAccess = { [weak self] in self?.enableKeyboard() }
        keyboardWorkspace = workspace
        return workspace
    }
    @MainActor private func updateKeyboardStatus(_ workspace: KeyboardWorkspace) {
        workspace.paused = paused
        workspace.keyboardEnabled = preferences.enabled.contains(.keyboard)
        workspace.needsInputAccess = workspace.keyboardEnabled && !testMode && !CGPreflightListenEventAccess()
    }
    @MainActor func toggleKeyboard() {
        if preferences.enabled.contains(.keyboard) {
            var prefs = preferences
            prefs.enabled.remove(.keyboard)
            update(prefs)
        } else {
            enableKeyboard()
        }
    }

    @MainActor private func enableKeyboard() {
        guard !testMode else { return }
        if !CGPreflightListenEventAccess(), !CGRequestListenEventAccess(),
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
        var prefs = preferences
        if prefs.enabled.insert(.keyboard).inserted {
            update(prefs)
        } else {
            retryKeyboard()
        }
    }
    func retryKeyboard() {
        guard !testMode, !paused, !locked, !sleeping, preferences.enabled.contains(.keyboard) else { return }
        if counter.retryKeyboard() { changed?() }
    }
    private let connections = DeviceWatch()
    private let queue = DispatchQueue(label: "MacDiary.recorder", qos: .utility)
    private let probes = DispatchQueue(label: "MacDiary.probes", qos: .utility)
    // Cancellation remains observable until the main queue has delivered
    // the result, even after SQL has finished on the background queue.
    final class ReadRequest {
        private let lock = NSLock()
        private var cancelled = false
        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }
        func cancel() {
            lock.lock()
            cancelled = true
            lock.unlock()
        }
    }
    enum ReadPurpose { case display, refresh, export, maintenance }
    private let reports = DispatchQueue(label: "MacDiary.reports", qos: .userInitiated)
    private let exports = DispatchQueue(label: "MacDiary.exports", qos: .utility)
    private let summaries = DispatchQueue(label: "MacDiary.summaries", qos: .background)
    private var backfillBefore: Date?
    private var backfillMonthBefore: Date?
    private var fillingCache = false
    private var store: DiaryStore?
    private var sensors = Sensors()
    private var alerts = Alerts()
    private var timer: Timer?
    private var observers = [NSObjectProtocol]()
    private var lockObserver: NSObjectProtocol?
    private var sleeping = false
    private var locked = false
    private var screenAsleep = false
    private var sessionInactive = false
    private var crashMonitor = CrashMonitor()
    private var pendingSamples = 0
    private var budgeting = false
    private var lastRollup = Date.distantPast
    private let testMode: Bool
    private let started = Date()

    init(defaults: UserDefaults = .standard, testMode: Bool = false) {
        self.defaults = defaults
        self.testMode = testMode
        preferences = Preferences(defaults)
        machine = Preferences.identity(defaults)
        counter.input = { [weak self] input, name, bundle in
            guard let workspace = self?.keyboardWorkspace else { return }
            // Let AppKit finish routing the original click and keep audio off the tap callback.
            let at = Date()
            DispatchQueue.main.async { [weak workspace] in
                workspace?.receive(input, app: name, bundleID: bundle, at: at)
            }
        }
        counter.liveChanged = { [weak self] available in
            MainActor.assumeIsolated {
                guard let self else { return }
                if available && self.defaults.bool(forKey: KeySoundPreferences.isEnabledStorageKey) {
                    _ = self.keyboard
                }
                if let workspace = self.keyboardWorkspace {
                    self.updateKeyboardStatus(workspace)
                    workspace.store.setLiveAvailable(available)
                }
            }
        }
    }

    func start(beforeSampling: (() -> Void)? = nil) {
        let folder = self.folder
        let custom = defaults.url(forKey: "storage") != nil
        let prefs = preferences
        queue.async {
            do {
                let store = try DiaryStore(folder: folder, create: !custom)
                self.store = store
                try store.register(self.machine, name: Host.current().localizedName ?? "Mac")
            } catch { self.failed(error) }
        }
        // The first window only needs the open database. Do not put budget
        // reconstruction, startup logs or hardware probes ahead of its read.
        beforeSampling?()
        queue.async {
            guard let store = self.store else { return }
            do {
                self.budgeting = !prefs.budgets.isEmpty
                try self.seed(store)
                if prefs.enabled.contains(.events), !self.testMode {
                    try self.startupEvents(store)
                }
                self.maintenance(store)
            } catch { self.failed(error) }
        }
        guard !testMode else { return }
        observeWorkspace()
        resume()
    }
    private func seed(_ store: DiaryStore) throws {
        var frames: [Frame] = []
        if budgeting {
            let from = min(Period.week.interval().start, Period.month.interval().start)
            let range = DateInterval(start: from, end: Date().addingTimeInterval(1))
            frames = try store.report(range, machine: machine, section: .overview).rows
        }
        alerts = Alerts()
        alerts.seed(frames, lastLive: try store.lastLive(machine))
    }
    private func maintenance(_ store: DiaryStore) {
        if Calendar.current.isDateInToday(lastRollup) {
            warmNextPeriod(store)
            return
        }
        lastRollup = Date()
        backfillBefore = nil
        backfillMonthBefore = nil
        let before = Calendar.current.date(byAdding: .day, value: -30, to: lastRollup)!
        queue.async { self.compactNextHour(store, before: before) }
    }
    private func compactNextHour(_ store: DiaryStore, before: Date) {
        guard self.store === store else { return }
        do {
            if try store.rollUpHour(machine: machine, before: before) != nil {
                queue.asyncAfter(deadline: .now() + 0.1) { self.compactNextHour(store, before: before) }
            } else {
                backfillBefore = Calendar.current.startOfDay(for: lastRollup)
                backfillMonthBefore = Calendar.current.dateInterval(of: .month, for: lastRollup)?.start
                warmNextPeriod(store)
            }
        } catch { failed(error) }
    }
    // Spread upgrades and days invalidated by retention over normal sample
    // ticks. No new background timer, and never a full history scan on launch.
    private func warmNextPeriod(_ store: DiaryStore) {
        guard !fillingCache else { return }
        let day = backfillBefore.flatMap { try? store.missingPeriod(.day, before: $0, machine: machine) }
        let month = backfillMonthBefore.flatMap { try? store.missingPeriod(.month, before: $0, machine: machine) }
        // Finish the most recent month as soon as its days are available,
        // even when an older year still has missing days.
        let buildMonth = month.map { (day?.end ?? .distantPast) <= $0.start } ?? false
        backfillBefore = buildMonth ? day?.end : day?.start
        backfillMonthBefore = buildMonth ? month?.start : month?.end
        guard let interval = buildMonth ? month : day else { return }
        fillingCache = true
        read(
            purpose: .maintenance,
            { reader in
                if buildMonth {
                    try reader.prepareAppMonth(interval, machine: self.machine)
                } else {
                    _ = try reader.report(interval, machine: self.machine, section: .year)
                }
            }, then: { _ in self.queue.async { self.fillingCache = false } })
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
            self?.counter.observe(
                note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, change: .activated)
        }
        observe(NSWorkspace.didLaunchApplicationNotification) { [weak self] note in
            self?.counter.observe(
                note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, change: .launched)
        }
        observe(NSWorkspace.didTerminateApplicationNotification) { [weak self] note in
            self?.counter.observe(
                note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, change: .terminated)
        }
        observe(NSWorkspace.willSleepNotification) { [weak self] _ in
            guard let self else { return }
            self.sample(force: true)
            self.sleeping = true
            self.updateAway()
            self.event("电脑休眠")
        }
        observe(NSWorkspace.didWakeNotification) { [weak self] _ in
            guard let self else { return }
            self.sleeping = false
            self.updateAway()
            self.event("电脑唤醒")
            self.resetSensors()
            self.sample(force: true)
        }
        observe(NSWorkspace.screensDidSleepNotification) { [weak self] _ in self?.screen(true) }
        observe(NSWorkspace.screensDidWakeNotification) { [weak self] _ in self?.screen(false) }
        observe(NSWorkspace.sessionDidResignActiveNotification) { [weak self] _ in self?.screen(true, session: true) }
        observe(NSWorkspace.sessionDidBecomeActiveNotification) { [weak self] _ in self?.screen(false, session: true) }
        // Locking can precede display sleep. End the session without resuming on unlock.
        lockObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.keyboardWorkspace?.store.stopRecording() }
        }
        observe(NSWorkspace.willPowerOffNotification) { [weak self] _ in self?.event("系统即将注销或关机") }
        observe(NSWorkspace.willUnmountNotification) { [weak self] _ in self?.connections.markUnmount() }
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            observe(name) { [weak self] _ in self?.sample() }
        }
    }
    private func screen(_ off: Bool, session: Bool = false) {
        if session {
            sessionInactive = off
            event(off ? "会话转为非活跃" : "会话恢复活跃")
        } else {
            screenAsleep = off
            event(off ? "屏幕休眠" : "屏幕唤醒")
        }
        locked = screenAsleep || sessionInactive
        updateAway()
    }
    private func updateAway() {
        let away = locked || sleeping
        counter.setAway(away)
        awayChanged?(away)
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
        afterSampling {
            do { try self.store?.save([frame]) } catch { self.failed(error) }
        }
    }
    func acknowledge() {
        warning = nil
        changed?()
    }
    func update(_ prefs: Preferences) {
        let restart = !paused && !testMode && preferences.enabled != prefs.enabled
        let reschedule = !paused && !testMode && preferences.samplingLevel != prefs.samplingLevel
        if restart || reschedule { sample(force: true) }
        preferences = prefs
        preferences.save()
        afterSampling {
            let wasBudgeting = self.budgeting
            self.budgeting = !prefs.budgets.isEmpty
            if !wasBudgeting, self.budgeting, let store = self.store {
                do { try self.seed(store) } catch { self.failed(error) }
            }
        }
        if restart {
            resume()
        } else if reschedule {
            // Preserve the device and process baselines when changing speed.
            scheduleTimer()
        }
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
        probes.async {
            self.sensors = Sensors()
            self.queue.async { self.alerts.resetConnections() }
        }
    }
    private func resume() {
        let restarting = paused || timer != nil
        paused = false
        timer?.invalidate()
        if restarting { resetSensors() }
        let started = Date()
        probes.async { self.crashMonitor = CrashMonitor(since: started) }
        connections.stop()
        if preferences.enabled.contains(.events) {
            connections.onChange = { [weak self] event, needsSample in
                guard let self, !self.sleeping else { return }
                self.record(event)
                if needsSample { self.sample() }
            }
            connections.start()
        }
        counter.start(preferences.enabled)
        updateAway()
        scheduleTimer()
        sample(force: true)
    }
    private func scheduleTimer() {
        timer?.invalidate()
        let intervals = preferences.samplingLevel.intervals
        let seconds = intervals.sample
        let timer = Timer(fire: Date().addingTimeInterval(seconds), interval: seconds, repeats: true) {
            [weak self] _ in self?.sample()
        }
        timer.tolerance = intervals.tolerance
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
    func sample(force: Bool = false) {
        guard !testMode, !paused, !sleeping, force || pendingSamples == 0 else { return }
        pendingSamples += 1
        let pollDevices = !connections.detected
        let activity = counter.take()
        let away = locked
        let prefs = preferences
        let now = Date()
        // Hardware and nettop can take seconds. Leave the writer free to
        // hand a new window a snapshot of the most recent committed sample.
        probes.async {
            guard self.queue.sync(execute: { self.store != nil }) else {
                DispatchQueue.main.async { self.pendingSamples -= 1 }
                return
            }
            let frame = self.sensors.read(
                machine: self.machine, at: now, activity: activity, prefs: prefs, away: away)
            let transitions = activity.transitions.map { date, event in
                Frame(id: "app-" + UUID().uuidString, machine: self.machine, date: date, origin: .event, event: event)
            }
            let crashes = prefs.enabled.isSuperset(of: [.events, .apps])
                ? self.crashMonitor.poll(machine: self.machine, at: now, force: force) : []
            let devices = pollDevices && prefs.enabled.contains(.events) ? Registry.thunderbolt() : []
            self.queue.async {
                defer { DispatchQueue.main.async { self.pendingSamples -= 1 } }
                guard let store = self.store else { return }
                do {
                    let events = self.alerts.evaluate(
                        frame, devices: devices, prefs: prefs, trackConnections: pollDevices)
                    let records = events.map { Frame(machine: self.machine, date: now, origin: .event, event: $0) }
                    try store.record(frame, events: records + transitions + crashes)
                    self.maintenance(store)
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
    // Changes, explicit refreshes and exports must stay ordered after already
    // captured activity. In particular a late sample must not undo a clear.
    private func afterSampling(_ operation: @escaping () -> Void) {
        probes.async { self.queue.async { operation() } }
    }
    #if DIARY_TEST
        func simulateProbe(_ operation: @escaping () -> Void) {
            probes.async { operation() }
        }
    #endif
    func work<T>(_ operation: @escaping (DiaryStore) throws -> T, then: @escaping (Result<T, Error>) -> Void) {
        afterSampling {
            let result = Result<T, Error> {
                guard let store = self.store else { throw DiaryError("无法打开数据库，请检查存储位置。") }
                return try operation(store)
            }
            DispatchQueue.main.async { then(result) }
        }
    }

    // SQLite WAL gives each reader a consistent snapshot while sampling continues.
    @discardableResult
    func read<T>(
        purpose: ReadPurpose = .display, _ operation: @escaping (DiaryStore) throws -> T,
        then: @escaping (Result<T, Error>) -> Void
    ) -> ReadRequest {
        let job = ReadRequest()
        let begin = { [self] in
            guard !job.isCancelled else { return }
            guard let writer = self.store else {
                DispatchQueue.main.async {
                    if !job.isCancelled { then(.failure(DiaryError("无法打开数据库，请检查存储位置。"))) }
                }
                return
            }
            let revision = writer.revision
            let url = writer.url
            let target: DispatchQueue
            switch purpose {
            case .display, .refresh: target = self.reports
            case .export: target = self.exports
            case .maintenance: target = self.summaries
            }
            target.async {
                guard !job.isCancelled else { return }
                let result = Result<T, Error> {
                    let reader = try DiaryStore(reading: url, cancelled: { job.isCancelled }) { entry in
                        self.queue.async {
                            // Do not resurrect cached data after a concurrent clear,
                            // import, retention pass or storage relocation.
                            guard self.store === writer, writer.revision == revision else { return }
                            try? writer.saveCache(entry)
                        }
                    }
                    return try reader.snapshot(operation)
                }
                DispatchQueue.main.async {
                    if !job.isCancelled { then(result) }
                }
            }
        }
        if purpose == .refresh || purpose == .export {
            afterSampling(begin)
        } else {
            queue.async { begin() }
        }
        return job
    }
    func relocate(to target: URL, then: @escaping (Result<String, Error>) -> Void) {
        afterSampling {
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
                self.lastRollup = .distantPast
                self.maintenance(new)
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
        MainActor.assumeIsolated { keyboardWorkspace?.finish() }
        timer?.invalidate()
        for token in observers { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        if let lockObserver { DistributedNotificationCenter.default().removeObserver(lockObserver) }
        if !paused && !testMode { sample(force: true) }
        counter.stop()
        connections.stop()
        probes.sync {}
        queue.sync {
            if !testMode { defaults.set(false, forKey: "running") }
            store = nil
        }
    }
}
