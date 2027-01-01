import AppKit
import Combine
import SwiftUI

/// One owner for keyboard windows, playback and recording, even when the dashboard refreshes.
@MainActor
final class KeyboardWorkspace: ObservableObject {
    let store: KeyDiaryStore
    let defaults: UserDefaults
    private var player: KeyboardVideoPlayer?
    var video: KeyboardVideoPlayer {
        if let player { return player }
        let video = KeyboardVideoPlayer()
        player = video
        return video
    }
    // Reuse a separately installed Key Diary's local demo without redistributing it.
    private(set) lazy var keyDiaryMovie: URL? = {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.MrSouthWall.KeyDiary") else {
            return nil
        }
        return Bundle(url: app)?.url(forResource: "BadApple", withExtension: "mp4")
    }()
    @Published private(set) var mode = KeyboardDisplayMode.statistics
    @Published private(set) var source = KeyboardStatisticsSource.combined
    @Published var loadingStatistics = false
    @Published private(set) var summary = KeyboardSummary()
    @Published private(set) var applications = [String]()
    @Published private(set) var selected = Set<String>()
    private var frame = Frame(machine: "", date: Date())
    private(set) var floating: NSPanel?
    private(set) var preview: NSWindow?
    private(set) var editor: NSWindow?
    weak var pane: KeyboardPaneHost?
    private var stopPanel: NSPanel?
    private var recordingObserver: AnyCancellable?
    var showMain: (() -> Void)?
    var layoutChanged: (() -> Void)?
    var appFilterChanged: (() -> Void)?
    var requestAccess: (() -> Void)?
    var showAll: (() -> Void)?
    var selectKeys: (() -> Void)?
    var adjustingPreferences = false
    @Published var paused = false
    @Published var keyboardEnabled = false
    @Published var needsInputAccess = false

    init(defaults: UserDefaults, testing: Bool) {
        self.defaults = defaults
        store = KeyDiaryStore(database: testing ? try! KeyDiaryDatabase(inMemory: true) : nil, defaults: defaults)
        recordingObserver = store.$isRecording.removeDuplicates().sink { [weak self] recording in
            if !recording { self?.stopPanel?.orderOut(nil) }
        }
    }

    var showsSummary: Bool { mode == .statistics }
    var hasDateFilter: Bool { mode == .statistics || mode == .playback }

    func update(from total: Frame) {
        // Never retain a period's process or disk tables while the page is closed.
        frame = Frame(machine: total.machine, date: total.date, stats: total.stats, keys: total.keys,
                      keyboardByApp: total.keyboardByApp)
        let names = (frame.keyboardByApp ?? [:]).keys.sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
        if names != applications { applications = names }
        let selection = selected.intersection(names)
        if selected != selection { selected = selection }
        let next = frame.keyboardSummary(for: selection)
        if summary != next { summary = next }
    }

    func receive(_ input: KeyboardInput, app: String?, bundleID: String?, at time: Date) {
        let visible = pane?.window?.isVisible == true && pane?.window?.isMiniaturized == false
        // A hidden keyboard with sound off needs no key labels or redraws. Finish
        // any key or mouse presses that began before the window was hidden.
        switch input {
        case .key(let code, let phase, _):
            guard store.isRecording || (visible && mode == .live) || floating?.isVisible == true
                    || defaults.bool(forKey: KeySoundPreferences.isEnabledStorageKey)
                    || (phase == .up && store.activeLiveKeys[code] != nil) || code == 57 else { return }
        case .mouse(let button, let down):
            guard store.isRecording || (visible && mode == .statistics && defaults.bool(forKey: "keyboard.mouse"))
                    || (!down && store.activeLiveMouseButtons.contains(button)) else { return }
        }
        store.receive(input, app: app, bundleID: bundleID, at: time)
    }

    func selectApp(_ name: String?) {
        if let name {
            if !selected.insert(name).inserted { selected.remove(name) }
        } else {
            selected.removeAll()
        }
        summary = frame.keyboardSummary(for: selected)
        appFilterChanged?()
    }

    func setSource(_ next: KeyboardStatisticsSource) {
        guard next != source else { return }
        source = next
        selected = []
        layoutChanged?()
    }

    func changeMode(_ next: KeyboardDisplayMode) {
        guard mode != next else { return }
        suspend()
        mode = next
        layoutChanged?()
        if next == .cinema { video.loadDemoIfNeeded() }
    }

    func suspend() {
        store.endLocalPreview()
        if loadingStatistics { loadingStatistics = false }
        store.stopRecording()
        store.stopPlayback()
        if mode == .cinema { video.suspend() }
        preview?.orderOut(nil)
    }

    func finish() {
        suspend()
        store.prepareForTermination()
        player?.cancelVideoExport()
        floating?.orderOut(nil)
        editor?.orderOut(nil)
    }

    func toggleRecording() {
        if store.isRecording { store.stopRecording(); return }
        guard store.liveAvailable, mode == .live else { return }
        let alert = NSAlert()
        alert.messageText = "录制这次键盘演示？"
        alert.informativeText = "录制期间会按顺序在本机保存键位和时间。若已开启应用日记或鼠标日记，还会记录前台应用或左右键点击。按键顺序可能暴露密码和聊天内容。请只在演示时开启，用悬浮条停止录制。离开实时页或锁屏也会停止。"
        alert.addButton(withTitle: "开始录制")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn, mode == .live else { return }

        // A recording session always has a visible stop control, including in other spaces.
        if stopPanel == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 226, height: 46),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.level = .floating
            panel.isMovableByWindowBackground = true
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let stop = ActionButton("停止", icon: "stop.fill") { [weak self] in self?.store.stopRecording() }
            let contents = UI.row([UI.icon("record.circle.fill", 16, color: .systemRed),
                                   UI.label("键盘录制中", .emphasis), UI.space(), stop])
            contents.pin(in: panel.contentView!, inset: 10)
            if let rect = NSApp.mainWindow?.screen?.visibleFrame {
                panel.setFrameTopLeftPoint(.init(x: rect.maxX - 246, y: rect.maxY - 18))
            } else { panel.center() }
            stopPanel = panel
        }
        stopPanel?.orderFrontRegardless()
        store.startRecording()
        if !store.isRecording { stopPanel?.orderOut(nil) }
    }

    func showFloating() {
        if floating == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 690, height: 330),
                                styleMask: [.borderless, .nonactivatingPanel, .resizable],
                                backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.title = "MacDiary · 悬浮键盘"
            panel.contentView = NSHostingView(rootView: ThemedKeyboard {
                FloatingKeyboardView(store: store) { [weak self] in
                    self?.floating?.orderOut(nil)
                    self?.showMain?()
                }
            }.defaultAppStorage(defaults))
            panel.center()
            panel.setFrameAutosaveName("MacDiaryFloatingKeyboard")
            floating = panel
        }
        floating?.orderFrontRegardless()
    }

    func showPreview() {
        if preview == nil {
            preview = window("原片对照", width: 460, height: 280, view: OriginalVideoPreviewView(player: video))
        }
        preview?.orderFrontRegardless()
    }

    func showEditor() {
        guard !store.isDataTransferInProgress else { return }
        store.stopRecording()
        if editor?.isVisible != true {
            editor = window("键盘日记 · 编辑记录", width: 1020, height: 660, view: DataEditorView(store: store))
        }
        editor?.makeKeyAndOrderFront(nil)
    }

    private func window<V: View>(_ title: String, width: CGFloat, height: CGFloat, view: V) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        window.title = title
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.defaultAppStorage(defaults))
        window.center()
        window.setFrameAutosaveName("MacDiary-" + title)
        return window
    }

    func chooseOriginal(locations: [KeyDiarySource.Location] = KeyDiarySource.locations()) {
        guard let window = pane?.window, window.attachedSheet == nil else { return }
        store.stopRecording()
        store.stopPlayback()
        var selection: [KeyDiarySource] = []
        let picker = KeyDiaryImportView(locations: locations) { [weak window] sources in
            guard let window, let sheet = window.attachedSheet else { return }
            selection = sources
            window.endSheet(sheet, returnCode: sources.isEmpty ? .cancel : .OK)
        }
        let sheet = NSWindow(contentViewController: NSHostingController(rootView: picker))
        sheet.styleMask = [.titled]
        window.beginSheet(sheet) { [weak self] result in
            if result == .OK { self?.beginImport(selection, mode: .merge) }
        }
    }

    func chooseImport(_ mode: DataImportMode) {
        store.stopRecording()
        guard let url = DataFilePanels.chooseImportFile() else { return }
        if mode == .replace {
            let alert = NSAlert()
            alert.messageText = "替换全部回放记录？"
            alert.informativeText = "先保存 JSON 备份，再用所选文件替换回放库中的按键和鼠标记录。Mac 日记的汇总统计会保留。"
            alert.addButton(withTitle: "备份并替换")
            alert.addButton(withTitle: "取消")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        beginImport([KeyDiarySource(file: url)], mode: mode)
    }

    private func beginImport(_ sources: [KeyDiarySource], mode: DataImportMode) {
        editor?.close()
        store.importData(from: sources, mode: mode) { [weak self] in
            guard let self else { return }
            self.source = .combined
            self.selected = []
            if self.mode != .playback {
                self.suspend()
                self.mode = .statistics
            }
            self.showAll?()
        }
    }

    func clearHistory() {
        let alert = NSAlert()
        alert.messageText = "永久清空键盘回放库？"
        alert.informativeText = "这会删除导入和录制的全部按键和鼠标点击。汇总统计、备份和原 Key Diary 数据库会保留。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "清空回放库").hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        editor?.close()
        store.clearAllRecords()
    }
}

struct ThemedKeyboard<Content: View>: View {
    @AppStorage(KeyDiaryTheme.appearanceStorageKey) private var appearance = AppAppearance.system.rawValue
    @AppStorage(KeyDiaryTheme.accentColorStorageKey) private var accent = KeyDiaryTheme.defaultAccentHex
    @Environment(\.colorScheme) private var system
    @ViewBuilder let content: Content

    var body: some View {
        let scheme = AppAppearance(rawValue: appearance)?.colorScheme ?? system
        content.keyDiaryAccent(hex: accent).environment(\.colorScheme, scheme)
    }
}
