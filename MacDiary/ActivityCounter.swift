import AppKit

extension Activity {
    mutating func countKey(_ code: Int64, isRepeat: Bool, isShortcut: Bool) {
        if isRepeat {
            stats.add(.repeats)
            return
        }
        if isShortcut { stats.add(.shortcuts) }
        stats.add(.keys)
        keys[String(code), default: 0] += 1
    }
}

// Main-run-loop aggregate counters. Never ask for characters, event text,
// clipboard, document titles or pointer positions.
final class ActivityCounter {
    private var activity = Activity()
    private var globalMouse: Any?
    private var localMouse: Any?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var enabled = Set<Section>()
    private var last = ProcessInfo.processInfo.systemUptime
    private var lastSample: TimeInterval?
    private var foreground: String?
    private var foregroundPID: pid_t?
    private var away = false
    private var metresPerPoint = 0.00026
    private var movement = 0.0
    private var scrolling = 0.0
    var keyboardAvailable: Bool { tap != nil }
    private var modifiers = Set<Int64>()

    func start(_ modules: Set<Section>) {
        stop()
        enabled = modules
        last = ProcessInfo.processInfo.systemUptime
        lastSample = nil
        let front = modules.contains(.apps) ? NSWorkspace.shared.frontmostApplication : nil
        foreground = front?.localizedName
        foregroundPID = front?.processIdentifier
        activity = Activity()
        movement = 0
        scrolling = 0
        if modules.contains(.keyboard) { startKeyboard() }
        if modules.contains(.mouse) {
            let id = CGMainDisplayID()
            let width = CGDisplayScreenSize(id).width
            let points = CGDisplayBounds(id).width
            if width > 0, points > 0 { metresPerPoint = width / points / 1000 }
            let mask: NSEvent.EventTypeMask = [
                .leftMouseDown, .rightMouseDown, .otherMouseDown, .mouseMoved, .leftMouseDragged, .rightMouseDragged,
                .otherMouseDragged, .scrollWheel,
            ]
            globalMouse = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] in self?.mouse($0) }
            localMouse = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
                self?.mouse(event)
                return event
            }
        }
    }
    func stop() {
        if let globalMouse { NSEvent.removeMonitor(globalMouse) }
        if let localMouse { NSEvent.removeMonitor(localMouse) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        globalMouse = nil
        localMouse = nil
        tap = nil
        source = nil
        modifiers.removeAll()
        enabled.removeAll()
    }
    private func startKeyboard() {
        guard CGPreflightListenEventAccess() else { return }
        let mask =
            (CGEventMask(1) << CGEventType.keyDown.rawValue) | (CGEventMask(1) << CGEventType.flagsChanged.rawValue)
        guard
            let port = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                eventsOfInterest: mask,
                callback: { _, type, event, context in
                    if let context {
                        let counter = Unmanaged<ActivityCounter>.fromOpaque(context).takeUnretainedValue()
                        counter.key(type, event)
                    }
                    return Unmanaged.passUnretained(event)
                }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return }
        tap = port
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }
    private func key(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        guard !away else { return }
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        if type == .flagsChanged {
            if modifiers.remove(code) != nil { return }
            modifiers.insert(code)
        } else if type != .keyDown {
            return
        }
        let repeated = type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let shortcut =
            type == .keyDown && !event.flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty
        activity.countKey(code, isRepeat: repeated, isShortcut: shortcut)
    }
    private func mouse(_ event: NSEvent) {
        guard !away else { return }
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            activity.stats.add(.clicks)
            activity.stats.add(event.type == .leftMouseDown ? .left : (event.type == .rightMouseDown ? .right : .other))
        case .scrollWheel:
            let points =
                hypot(event.scrollingDeltaX, event.scrollingDeltaY) * (event.hasPreciseScrollingDeltas ? 1 : 10)
            scrolling += points
        default:
            movement += hypot(event.deltaX, event.deltaY)
        }
    }
    private func accountTime() {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = max(0, now - last)
        last = now
        guard !away else { return }
        activity.stats.add(.awake, elapsed)
        var idle = Double.greatestFiniteMagnitude
        for type in [
            CGEventType.mouseMoved, .keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel, .leftMouseDragged,
        ] {
            idle = min(idle, CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: type))
            if idle <= 60 { break }
        }
        let active = min(elapsed, max(0, elapsed - max(0, idle - 60)))
        activity.stats.add(.active, active)
        if let foreground, enabled.contains(.apps) {
            activity.apps[foreground, default: Values()].add(.foreground, elapsed)
            activity.apps[foreground, default: Values()].add(.active, active)
        }
    }
    enum Change { case launched, activated, terminated }
    func observe(_ app: NSRunningApplication?, change: Change) {
        guard enabled.contains(.apps), let app, let name = app.localizedName else { return }
        observe(name, pid: app.processIdentifier, change: change, regular: app.activationPolicy == .regular)
    }
    func observe(_ name: String, pid: pid_t, change: Change, regular: Bool, at date: Date = Date()) {
        guard enabled.contains(.apps) else { return }
        let title: String
        switch change {
        case .launched:
            activity.apps[name, default: Values()].add(.launches)
            guard regular else { return }
            title = "应用启动"
        case .terminated:
            if pid == foregroundPID {
                accountTime()
                foreground = nil
                foregroundPID = nil
            }
            guard regular else { return }
            title = "应用退出"
        case .activated:
            guard pid != foregroundPID else { return }
            accountTime()
            foreground = name
            foregroundPID = pid
            guard !away else { return }
            activity.apps[name, default: Values()].add(.switches)
            title = "切入前台"
        }
        // Flushed in the same SQLite transaction as the next sample.
        if enabled.contains(.events) { activity.transitions.append((date, DiaryEvent(title, name))) }
    }
    func setAway(_ value: Bool) {
        accountTime()
        away = value
        modifiers.removeAll()
    }
    func take() -> Activity {
        accountTime()
        if let lastSample, last >= lastSample { activity.stats[.sampleSpan] = last - lastSample }
        lastSample = last
        if enabled.contains(.apps), !enabled.isDisjoint(with: [.performance, .memory, .disks, .network]) {
            for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
                activity.running[app.processIdentifier] = app.localizedName
            }
        }
        if keyboardAvailable {
            for metric in [Metric.keys, .shortcuts, .repeats] { activity.stats.add(metric, 0) }
        }
        if enabled.contains(.mouse) {
            for metric in [Metric.clicks, .left, .right, .other] { activity.stats.add(metric, 0) }
            activity.stats[.movement] = movement * metresPerPoint
            activity.stats[.scroll] = scrolling * metresPerPoint
            movement = 0
            scrolling = 0
        }
        defer { activity = Activity() }
        return activity
    }
}
