import AppKit
import IOKit.pwr_mgt

/// Owned by the menu switch, independently of the recorder's sampling timer.
final class SleepPrevention {
    private let system = ProcessInfo.processInfo.beginActivity(
        options: .idleSystemSleepDisabled, reason: "MacDiary · 阻止电脑休眠")
    private var display: NSObjectProtocol?
    private var userActivity = IOPMAssertionID(kIOPMNullAssertionID)
    private var timer: Timer?
    private var away = false

    init() {
        refresh()
        let timer = Timer(timeInterval: 20, repeats: true) { [weak self] _ in self?.refresh() }
        timer.tolerance = 2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func setAway(_ away: Bool) {
        guard self.away != away else { return }
        self.away = away
        refresh()
    }

    private func refresh() {
        // Declaring activity can wake a dark display. Respect manual sleep, lock and user switching.
        guard !away, CGDisplayIsAsleep(CGMainDisplayID()) == 0,
              let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              session[kCGSessionOnConsoleKey] as? Bool == true,
              session["CGSSessionScreenIsLocked"] as? Bool != true else {
            releaseDisplay()
            return
        }
        if display == nil {
            display = ProcessInfo.processInfo.beginActivity(
                options: .idleDisplaySleepDisabled, reason: "MacDiary · 保持屏幕常亮")
        }
        // Renew the same assertion for the idle screen saver without sending keyboard or mouse events.
        let result = IOPMAssertionDeclareUserActivity("MacDiary · 保持会话活跃" as CFString,
                                                     kIOPMUserActiveLocal, &userActivity)
        if result != kIOReturnSuccess { releaseUserActivity() }
    }

    private func releaseUserActivity() {
        guard userActivity != kIOPMNullAssertionID else { return }
        IOPMAssertionRelease(userActivity)
        userActivity = IOPMAssertionID(kIOPMNullAssertionID)
    }

    private func releaseDisplay() {
        releaseUserActivity()
        if let display {
            ProcessInfo.processInfo.endActivity(display)
            self.display = nil
        }
    }

    deinit {
        timer?.invalidate()
        releaseDisplay()
        ProcessInfo.processInfo.endActivity(system)
    }
}
