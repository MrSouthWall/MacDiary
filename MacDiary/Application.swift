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

final class Application: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let recorder: Recorder
    private(set) var status: NSStatusItem?
    private(set) var main: MainWindow?
    private var preparation: Timer?
    private var preparedWindow: MainWindow?
    private let menu = NSMenu()
    private let overview = NSMenuItem()
    private let io = NSMenuItem()
    private let alertItem = NSMenuItem()
    private let pauseItem = NSMenuItem()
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
        status.button?.toolTip = "MacDiary · Mac日记"
        menu.delegate = self
        let open = add("打开 MacDiary", action: #selector(openWindow), key: "o")
        open.image = NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)
        menu.addItem(.separator())
        menu.addItem(overview)
        menu.addItem(io)
        alertItem.action = #selector(showEvents)
        alertItem.target = self
        menu.addItem(alertItem)
        menu.addItem(.separator())
        for (s, title, action) in [
            ("externaldrive", "硬盘日记", #selector(showDisks)), ("clock.arrow.circlepath", "时间回溯", #selector(showReplay)),
        ] {
            add(title, action: action).image = NSImage(systemSymbolName: s, accessibilityDescription: nil)
        }
        menu.addItem(.separator())
        pauseItem.target = self
        pauseItem.action = #selector(pause)
        menu.addItem(pauseItem)
        add("设置…", action: #selector(settings), key: ",")
        menu.addItem(.separator())
        add("退出 MacDiary", action: #selector(quit), key: "q")
        status.menu = menu
        installMenu()
        recorder.changed = { [weak self] in self?.changed() }
        changed()
    }
    @discardableResult private func add(_ title: String, action: Selector, key: String = "") -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
        item.target = self
        return item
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
    func menuNeedsUpdate(_ menu: NSMenu) {
        let v = recorder.latest?.stats ?? Values()
        overview.title = recorder.failure != nil ? "数据库不可用，请检查设置" : "CPU \(v.text(.cpu))    内存 \(v.text(.memory))"
        let duration = v[.sampleSpan] ?? v.n(.awake)
        if duration > 0, let r = v[.read], let w = v[.write] {
            io.title = "读 \(Fmt.bytes(r/duration))/s    写 \(Fmt.bytes(w/duration))/s"
        } else {
            io.title = recorder.paused ? "已暂停记录" : "等待下一次采样"
        }
        alertItem.title = "查看提醒 · " + (recorder.warning?.title ?? "")
        alertItem.isHidden = recorder.warning == nil
        pauseItem.title = recorder.paused ? "继续记录" : "暂停记录"
        pauseItem.image = NSImage(
            systemSymbolName: recorder.paused ? "play.circle" : "pause.circle", accessibilityDescription: nil)
    }
    // Only prepare AppKit controls when the pointer rests on a window command.
    // No launch-time hidden window, report query or additional monitoring timer.
    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        preparation?.invalidate()
        guard main == nil, preparedWindow == nil, let action = item?.action,
            [#selector(openWindow), #selector(settings), #selector(showDisks), #selector(showReplay), #selector(showEvents)]
                .contains(action)
        else { return }
        let timer = Timer(fire: Date().addingTimeInterval(0.08), interval: 0, repeats: false) { [weak self] _ in
            guard let self, self.main == nil else { return }
            self.preparedWindow = MainWindow(recorder: self.recorder, initial: nil)
        }
        preparation = timer
        RunLoop.main.add(timer, forMode: .eventTracking)
    }
    func menuDidClose(_ menu: NSMenu) {
        preparation?.invalidate()
        preparation = nil
        // AppKit may deliver the selected action just after closing the menu.
        guard let preparedWindow else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self, weak preparedWindow] in
            if self?.preparedWindow === preparedWindow { self?.preparedWindow = nil }
        }
    }
    private func changed() {
        let warning = recorder.warning != nil || recorder.failure != nil
        let symbol =
            warning ? "exclamationmark.triangle.fill" : recorder.paused ? "pause.circle" : "waveform.path.ecg.rectangle"
        let icon =
            NSImage(systemSymbolName: symbol, accessibilityDescription: "MacDiary")
            ?? NSImage(systemSymbolName: "chart.bar", accessibilityDescription: "MacDiary")
        icon?.isTemplate = true
        status?.button?.image = icon
        status?.button?.contentTintColor = warning ? .systemRed : nil
        main?.update()
    }
    @objc func openWindow() { present() }
    private func present(_ section: Section? = nil) {
        preparation?.invalidate()
        if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        if let main {
            if let section {
                main.navigate(section)
            } else if main.window?.isVisible != true {
                main.dashboard.reload()
            }
        } else if let preparedWindow {
            main = preparedWindow
            self.preparedWindow = nil
            preparedWindow.navigate(section ?? .overview)
        } else {
            main = MainWindow(recorder: recorder, initial: section ?? .overview)
        }
        main?.sidebar.status(recorder)
        main?.window?.deminiaturize(nil)
        main?.showWindow(nil)
    }
    @objc private func settings() { present(.settings) }
    @objc private func showEvents() {
        recorder.acknowledge()
        present(.events)
    }
    @objc private func showDisks() { present(.disks) }
    @objc private func showReplay() { present(.replay) }
    @objc private func pause() { recorder.togglePause() }
    @objc private func quit() { NSApp.terminate(nil) }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openWindow()
        return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) {
        main?.dashboard.trace?.stop()
        recorder.finish()
        if let status { NSStatusBar.system.removeStatusItem(status) }
    }
}
