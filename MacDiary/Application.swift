import AppKit

#if !DIARY_TEST
    @main
    struct MacDiary {
        static func main() {
            let app = NSApplication.shared
            let delegate = Application()
            app.delegate = delegate
            app.setActivationPolicy(.accessory)
            withExtendedLifetime(delegate) { app.run() }
        }
    }
#endif

final class Application: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    let recorder: Recorder
    private(set) var status: NSStatusItem?
    private var meter: StatusMeter?
    private(set) var main: MainWindow?
    private(set) var panel: StatusPanel?
    private let popover = NSPopover()
    private var outsideClickMonitors: [Any] = []
    private var sleepActivity: NSObjectProtocol?
    init(recorder: Recorder = Recorder()) { self.recorder = recorder }

    func applicationDidFinishLaunching(_ notification: Notification) {
        configure()
        recorder.start {
            if !self.recorder.defaults.bool(forKey: "seenWindow") {
                self.recorder.defaults.set(true, forKey: "seenWindow")
                self.openWindow()
            }
        }
    }
    func configure() {
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        self.status = status
        meter = StatusMeter(status: status)
        status.button?.target = self
        status.button?.action = #selector(togglePanel)
        status.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        // A closing animation can swallow the next click on the status item.
        popover.animates = false
        popover.behavior = .transient
        popover.delegate = self
        setSleepPrevention(recorder.defaults.bool(forKey: "preventIdleSleep"))
        installMenu()
        meter?.onReading = { [weak self] reading in self?.panel?.display(reading) }
        recorder.awayChanged = { [weak self] away in self?.meter?.setAway(away) }
        recorder.changed = { [weak self] in self?.changed() }
        changed()
    }
    @objc private func togglePanel() {
        guard let button = status?.button else { return }
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        if panel == nil {
            let controller = StatusPanel(application: self)
            popover.contentViewController = controller
            // Notices share the title row and never resize an open popover.
            popover.contentSize = controller.view.fittingSize
            panel = controller
        }
        updatePanel()
        meter?.setPanelVisible(true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }
    func popoverDidShow(_ notification: Notification) {
        // A status item can show the popover while another application stays active.
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        let global = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            self?.popover.performClose(nil)
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
            if let self, event.window !== self.panel?.view.window, event.window !== self.status?.button?.window {
                self.popover.performClose(nil)
            }
            return event
        }
        outsideClickMonitors = [global, local].compactMap { $0 }
    }
    func popoverDidClose(_ notification: Notification) {
        for monitor in outsideClickMonitors { NSEvent.removeMonitor(monitor) }
        outsideClickMonitors.removeAll()
        meter?.setPanelVisible(false)
    }
    private func updatePanel() {
        guard let panel else { return }
        panel.update(recorder, preventingSleep: sleepActivity != nil)
    }
    private func installMenu() {
        let menu = NSMenu()
        let app = NSMenu()
        let top = menu.addItem(withTitle: "MacDiary", action: nil, keyEquivalent: "")
        top.submenu = app
        app.addItem(
            withTitle: "关于 MacDiary", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: "")
        app.addItem(withTitle: "设置…", action: #selector(settings), keyEquivalent: ",").target = self
        app.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        app.addItem(withTitle: "退出 MacDiary", action: #selector(quit), keyEquivalent: "q").target = self
        let edit = NSMenu(title: "编辑")
        menu.addItem(withTitle: "编辑", action: nil, keyEquivalent: "").submenu = edit
        for (name, key, selector) in [
            ("撤销", "z", "undo:"), ("剪切", "x", "cut:"), ("复制", "c", "copy:"), ("粘贴", "v", "paste:"),
            ("全选", "a", "selectAll:"),
        ] {
            edit.addItem(withTitle: name, action: NSSelectorFromString(selector), keyEquivalent: key)
        }
        NSApp.mainMenu = menu
    }
    private func changed() {
        meter?.update(recorder)
        updatePanel()
        main?.update()
    }
    func customize(_ change: (inout Preferences) -> Void) {
        var prefs = recorder.preferences
        change(&prefs)
        if prefs.statusMetric == recorder.preferences.statusMetric && prefs.statusIcon == recorder.preferences.statusIcon {
            // Clicking the current option must keep it highlighted.
            updatePanel()
            return
        }
        recorder.update(prefs)
        if let dashboard = main?.dashboard, dashboard.section == .settings, dashboard.detail == nil {
            dashboard.render()
        }
    }
    @objc func openWindow() { present() }
    private func present(_ section: Section? = nil) {
        popover.performClose(nil)
        if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        if let main {
            if let section {
                main.navigate(section)
            } else if main.window?.isVisible != true {
                main.dashboard.reload()
            }
        } else {
            main = MainWindow(recorder: recorder, initial: section ?? .overview)
        }
        main?.sidebar.status(recorder)
        main?.window?.deminiaturize(nil)
        main?.showWindow(nil)
    }
    @objc func settings() { present(.settings) }
    func openKeyboard() { present(.keyboard) }
    @MainActor func floatKeyboard() {
        popover.performClose(nil)
        recorder.keyboard.showMain = { [weak self] in self?.openKeyboard() }
        recorder.keyboard.showFloating()
    }
    func applicationDidBecomeActive(_ notification: Notification) { recorder.retryKeyboard() }
    func applicationDidHide(_ notification: Notification) { recorder.keyboardWorkspace?.suspend() }
    func showEvents() {
        recorder.acknowledge()
        present(.events)
    }
    func toggleSleepPrevention() {
        let enabled = sleepActivity == nil
        recorder.defaults.set(enabled, forKey: "preventIdleSleep")
        setSleepPrevention(enabled)
    }
    private func setSleepPrevention(_ enabled: Bool) {
        if enabled && sleepActivity == nil {
            sleepActivity = ProcessInfo.processInfo.beginActivity(
                options: .idleSystemSleepDisabled, reason: "MacDiary · 阻止电脑休眠")
        } else if !enabled, let sleepActivity {
            ProcessInfo.processInfo.endActivity(sleepActivity)
            self.sleepActivity = nil
        }
        updatePanel()
    }
    @objc func quit() { NSApp.terminate(nil) }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openWindow()
        return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) {
        popover.close()
        setSleepPrevention(false)
        recorder.awayChanged = nil
        recorder.changed = nil
        meter?.stop()
        main?.dashboard.trace?.stop()
        recorder.finish()
        if let status { NSStatusBar.system.removeStatusItem(status) }
    }
}
