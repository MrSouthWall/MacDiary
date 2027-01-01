import AppKit
import SwiftUI

extension Dashboard {
    func keyboardPage() {
        let workspace = recorder.keyboard
        let showingSummary = workspace.showsSummary
        let source = workspace.source
        if showingSummary {
            workspace.update(from: report.total)
        } else if workspace.hasDateFilter {
            workspace.store.selectRange(range)
        }
        workspace.showMain = { [weak self] in
            guard let self else { return }
            self.navigate(.keyboard)
            self.view.window?.makeKeyAndOrderFront(nil)
            if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        }
        workspace.showAll = { [weak self] in
            guard let self, self.section == .keyboard else { return }
            self.machine = self.recorder.machine
            self.select(.all)
        }
        workspace.store.historyChanged = { [weak self] in
            guard let self, self.section == .keyboard else { return }
            self.reload()
        }
        workspace.layoutChanged = { [weak self] in
            guard let self, self.section == .keyboard, self.detail == nil else { return }
            self.select(self.period)
        }
        workspace.appFilterChanged = { [weak self] in
            guard let self, self.section == .keyboard, self.detail == nil else { return }
            self.render(top: true)
        }
        workspace.selectKeys = { [weak self] in self?.openDetail(.keys) }
        let counts = workspace.summary.keys
        if detail == .keys {
            let sorted = counts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            let total = sorted.reduce(0.0) { $0 + Double($1.value) }
            guard total > 0 else {
                add(UI.empty("这段时间暂无键位记录", icon: "keyboard"))
                return
            }
            let rows = sorted.map { code, count in
                let share = Double(count) * 100 / total
                let label = UInt16(code).map { KeyCodeResolver.label(for: $0) } ?? "—"
                return DiaryTable.Row(code, [label, code, "\(count)", Metric.cpu.format(share)], [Double(count), share])
            }
            add(UI.card([UI.title("键位热图", symbol: "keyboard", trailing: UI.heatScale()), KeyMap(counts)]))
            add(UI.card([DiaryTable(["键位", "物理键码", "次数", "占比"], rows: rows, height: 420, barColumn: 2)]))
            return
        }

        if mountedKeyboard == nil {
            let host = KeyboardPaneHost(workspace)
            let card = UI.card([host])
            host.card = card
            workspace.pane = host
            add(card)
        }
        guard workspace.showsSummary else { return }
        let stats = report.total.stats
        guard stats[.keys] != nil || report.total.hasKeyboardActivity else {
            if !workspace.loadingStatistics { add(UI.empty("这段时间暂无记录", icon: "keyboard")) }
            return
        }
        let all = workspace.selected.isEmpty
        let summary = workspace.summary
        var values = [
            ("键盘敲击", all ? stats.text(.keys) : Metric.keys.format(Double(counts.values.reduce(0, +))), "keyboard")
        ]
        let showClicks = source == .history || (source == .combined && (stats.n(.left) + stats.n(.right) > 0))
        if showClicks {
            values.append(("左键点击", Metric.left.format(Double(summary.left)), "computermouse"))
            values.append(("右键点击", Metric.right.format(Double(summary.right)), "computermouse"))
        }
        if stats[.shortcuts] != nil || stats[.repeats] != nil {
            let note = showClicks ? " · 日记" : ""
            values.append(("组合键" + note, all ? stats.text(.shortcuts) : Metric.shortcuts.format(Double(summary.shortcuts)), "command"))
            values.append(("长按连发" + note, all ? stats.text(.repeats) : Metric.repeats.format(Double(summary.repeats)), "repeat"))
            if showClicks {
                values.append(("使用键位", counts.values.filter { $0 > 0 }.count.formatted() + " 个", "square.grid.3x3"))
            }
        }
        add(UI.grid(values, tinted: true))
        let metrics: [Metric] = source == .history || (showClicks && stats[.shortcuts] == nil)
            ? [.keys, .left, .right] : [.keys, .shortcuts]
        if all {
            add(chart("输入习惯", metrics, unitControl: true))
        } else {
            let names = workspace.selected
            add(chart("输入习惯", metrics, unitControl: true) { frame in
                let data = frame.keyboardSummary(for: names)
                var stats = Values()
                stats[.keys] = Double(data.keys.values.reduce(0, +))
                stats[.left] = Double(data.left)
                stats[.right] = Double(data.right)
                if frame.stats[.shortcuts] != nil { stats[.shortcuts] = Double(data.shortcuts) }
                return stats
            })
        }
    }
}

/// The scroll view drives width. Give the keyboard its original aspect ratio, plus the
/// exact height of the current controls, without imposing a minimum SwiftUI window size.
final class KeyboardPaneHost: NSView {
    let mode: KeyboardDisplayMode
    weak var card: NSView?
    private let live: Bool
    private weak var workspace: KeyboardWorkspace?

    init(_ workspace: KeyboardWorkspace) {
        self.workspace = workspace
        mode = workspace.mode
        live = workspace.mode == .live
        super.init(frame: .zero)
        func embed<V: View>(_ view: V) -> NSView {
            let host = NSHostingView(rootView: view.defaultAppStorage(workspace.defaults))
            if #available(macOS 13, *) { host.sizingOptions = [] }
            return host
        }
        let tools = embed(KeyboardTools(workspace: workspace, store: workspace.store)).fixed(nil, 28)
        let stage: NSView
        let controls: NSView
        if workspace.mode == .cinema {
            stage = embed(CinemaKeyboard(video: workspace.video))
            controls = embed(KeyboardCinemaPane(workspace: workspace, video: workspace.video)).fixed(nil, 99)
        } else {
            stage = embed(VisualKeyboard(workspace: workspace, store: workspace.store))
            controls = embed(KeyboardControls(workspace: workspace, store: workspace.store))
                .fixed(nil, workspace.mode == .playback ? 150 : 26)
        }
        let ideal = stage.heightAnchor.constraint(equalTo: stage.widthAnchor, multiplier: 470 / 1072)
        ideal.priority = .init(800)
        NSLayoutConstraint.activate([ideal, stage.heightAnchor.constraint(lessThanOrEqualToConstant: 545)])
        UI.column([tools, UI.divider(), stage, UI.divider(), controls], gap: 10).pin(in: self)
    }
    required init?(coder: NSCoder) { fatalError() }

    // Only the live pane handles typing locally. Leave text fields, menus and shortcuts alone.
    override var acceptsFirstResponder: Bool { live }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if live, let window {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
            endPreview()
        }
        super.viewWillMove(toWindow: newWindow)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard live, window != nil else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(endPreview),
                                               name: NSWindow.didResignKeyNotification, object: window)
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, window.attachedSheet == nil,
                  !(window.firstResponder is NSTextView) else { return }
            window.makeFirstResponder(self)
        }
    }
    @objc private func endPreview() { workspace?.store.endLocalPreview() }
    override func resignFirstResponder() -> Bool {
        endPreview()
        return super.resignFirstResponder()
    }

    private var localPreview: KeyDiaryStore? {
        guard live, let workspace, workspace.mode == .live, !workspace.paused, !workspace.store.liveAvailable,
              let window, window.firstResponder === self, window.attachedSheet == nil else { return nil }
        return workspace.store
    }

    override func keyDown(with event: NSEvent) {
        if !live || event.modifierFlags.contains(.command) || event.keyCode == 48 {
            super.keyDown(with: event)
        } else if !event.isARepeat {
            localPreview?.previewLocalKey(event.keyCode, phase: .down, caps: event.modifierFlags.contains(.capsLock))
        }
    }

    override func keyUp(with event: NSEvent) {
        guard let store = localPreview, store.activeLiveKeys[event.keyCode] != nil else {
            super.keyUp(with: event)
            return
        }
        store.previewLocalKey(event.keyCode, phase: .up, caps: event.modifierFlags.contains(.capsLock))
    }

    override func flagsChanged(with event: NSEvent) {
        defer { super.flagsChanged(with: event) }
        guard let store = localPreview else { return }
        let code = event.keyCode
        let caps = event.modifierFlags.contains(.capsLock)
        if code == 57 {
            if caps != store.isCapsLockEnabled { store.previewLocalKey(code, phase: .down, caps: caps) }
        } else if let flag = KeyCodeResolver.modifierFlag(for: code) {
            let pressed = event.modifierFlags.contains(flag) && store.activeLiveKeys[code] == nil
            store.previewLocalKey(code, phase: pressed ? .down : .up, caps: caps)
        }
    }
}

private struct KeyboardTools: View {
    @ObservedObject var workspace: KeyboardWorkspace
    @ObservedObject var store: KeyDiaryStore
    @AppStorage(KeySoundPreferences.isEnabledStorageKey) private var sound = false
    @State private var preferences = false

    var body: some View {
        HStack(spacing: 10) {
            Picker("键盘模式", selection: Binding(get: { workspace.mode }, set: { mode in
                // AppKit replaces the current hosting view when modes change.
                DispatchQueue.main.async { workspace.changeMode(mode) }
            })) {
                ForEach(KeyboardDisplayMode.allCases) { mode in Text(mode.title).tag(mode) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 263)
            if workspace.loadingStatistics {
                ProgressView().controlSize(.small).help("正在汇总键盘记录…")
            }
            Spacer(minLength: 4)
            Button { workspace.showFloating() } label: { Label("悬浮", systemImage: "rectangle.on.rectangle") }
                .help("打开可拖动和缩放的实时悬浮键盘")
            Button { sound.toggle() } label: {
                Image(systemName: sound ? "speaker.wave.2.fill" : "speaker.slash")
                    .foregroundColor(sound ? .accentColor : .secondary)
                    .frame(width: 16)
            }
            .help(sound ? "关闭按键音效" : "开启按键音效")
            .accessibilityLabel(sound ? "关闭按键音效" : "开启按键音效")
            Button { preferences = true } label: { Image(systemName: "slider.horizontal.3") }
                .help("键盘外观与音效")
                .accessibilityLabel("键盘外观与音效")
                .popover(isPresented: $preferences) { KeyboardPreferences(store: store) }
                .onChange(of: preferences) { workspace.adjustingPreferences = $0 }
                .onDisappear { workspace.adjustingPreferences = false }
            dataMenu
        }
        .onChange(of: sound) { on in if !on { store.stopPlaybackSounds() } }
        .alert(item: $store.dataTransferNotice) { notice in
            Alert(title: Text(notice.title), message: Text(notice.message), dismissButton: .default(Text("好")))
        }
    }

    private var dataMenu: some View {
        Menu {
            Text("回放库 · \(store.recordCount.formatted()) 次按键 · \(store.mouseClickRecordCount.formatted()) 次点击")
            Button("查看与编辑按键…") { workspace.showEditor() }
            Divider()
            Button("从这台 Mac 的 Key Diary 导入…") { workspace.chooseOriginal() }
            Button("合并导入…") { workspace.chooseImport(.merge) }
            Button("替换导入…") { workspace.chooseImport(.replace) }
            Menu("导出全部回放记录") {
                ForEach(DataTransferFormat.allCases) { format in
                    Button(format.title + "…") {
                        guard let url = DataFilePanels.chooseExportFile(format: format) else { return }
                        store.exportData(format: format, to: url)
                    }
                }
            }.disabled(!store.hasExportableData)
            Divider()
            Button("在访达中显示回放库") {
                NSWorkspace.shared.activateFileViewerSelecting([KeyDiaryDatabase.defaultDatabaseURL])
            }
            Button("清空回放库…", role: .destructive) { workspace.clearHistory() }
                .disabled(!store.hasExportableData)
        } label: {
            Text(store.loadingHistoryInfo ? "读取中" : store.isDataTransferInProgress ? "处理中" : "数据")
        }
        .fixedSize()
        .disabled(store.loadingHistoryInfo || store.isDataTransferInProgress || store.isPlaybackVideoExportInProgress || store.isRecording)
        .help("管理键盘回放库，独立于 Mac 日记的汇总归档")
    }
}

private struct VisualKeyboard: View {
    @ObservedObject var workspace: KeyboardWorkspace
    @ObservedObject var store: KeyDiaryStore
    @AppStorage("keyboard.layout") private var layout = KeyboardLayoutMode.qwerty
    @AppStorage("keyboard.mouse") private var mouse = false

    var body: some View {
        ThemedKeyboard {
            HStack(spacing: 12) {
                KeyboardStage(
                    activeKeyDescription: workspace.mode == .live ? store.activeLiveKeySummary : store.activePlaybackKey,
                    activeKeyCodes: activeCodes,
                    isCapsLockEnabled: workspace.mode != .playback && store.isCapsLockEnabled,
                    displayMode: workspace.mode,
                    layoutMode: workspace.mode == .statistics ? layout : .qwerty,
                    isPlaying: store.isPlaying, keyCounts: heatmap, alignsToTop: false,
                    pixelFrame: nil, pixelColorMode: nil
                )
                .environment(\.keyboardPreviewStore, workspace.mode == .live && !workspace.paused ? store : nil)
                if workspace.mode == .statistics && mouse {
                    AppleMouseStatisticsView(counts: clicks, pressedButtons: store.activeLiveMouseButtons)
                        .frame(width: 136)
                }
            }
        }
    }

    private var activeCodes: Set<UInt16> {
        if workspace.mode == .live { return store.activeLiveKeyCodes }
        if workspace.mode == .playback, let code = store.activePlaybackKeyCode { return [code] }
        return []
    }

    private var heatmap: [UInt16: Int] {
        guard workspace.mode == .statistics else { return [:] }
        return workspace.summary.keys.reduce(into: [:]) { result, entry in
            if let key = UInt16(entry.key) { result[key, default: 0] += entry.value }
        }
    }

    private var clicks: MouseClickCounts {
        return MouseClickCounts(left: workspace.summary.left, right: workspace.summary.right)
    }

}

private struct KeyboardControls: View {
    @ObservedObject var workspace: KeyboardWorkspace
    @ObservedObject var store: KeyDiaryStore
    @AppStorage("keyboard.layout") private var layout = KeyboardLayoutMode.qwerty
    @AppStorage("keyboard.mouse") private var mouse = false
    @State private var speed = false
    @State private var exporting = false
    @State private var lastPress: String?

    var body: some View {
        switch workspace.mode {
        case .playback: playback
        case .statistics: statistics
        case .live:
            live.onChange(of: store.activeLiveKeySummary) { value in
                if let value { lastPress = value }
            }
        case .cinema: EmptyView()
        }
    }

    private var live: some View {
        HStack {
            Circle().fill(store.isRecording ? Color.red : store.liveAvailable ? .green : .secondary)
                .frame(width: 8, height: 8)
            Text(store.liveAvailable ? (store.isRecording ? "正在录制" : "实时键盘") : (workspace.paused ? "已暂停实时键盘" : "仅本窗口"))
                .fontWeight(.medium)
            if !workspace.paused {
                Text(store.activeLiveKeySummary ?? lastPress.map { "最近按键  " + $0 } ?? (store.liveAvailable ? "等待按键" : "按键或点按键帽试用"))
                    .foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if store.liveAvailable {
                Text(store.isRecording ? "按键顺序将保存到本机" : "仅汇总次数").foregroundStyle(.secondary).font(.caption)
                Button { workspace.toggleRecording() } label: {
                    Label(store.isRecording ? "停止录制" : "录制演示…",
                          systemImage: store.isRecording ? "stop.fill" : "record.circle")
                }
                .disabled(store.loadingHistoryInfo || store.isDataTransferInProgress || store.isPlaybackVideoExportInProgress)
            } else if !workspace.paused {
                if workspace.keyboardEnabled {
                    Text(workspace.needsInputAccess ? "全局需输入监控权限" : "全局未连接")
                        .foregroundStyle(.secondary).font(.caption)
                }
                Button(!workspace.keyboardEnabled ? "开启全局统计…" : workspace.needsInputAccess ? "输入监控设置…" : "重新连接") {
                    workspace.requestAccess?()
                }
                .help("全局按键和音效需要输入监控权限。授权后返回此处，若系统提示重启，请退出并重新打开 MacDiary。")
            }
        }
    }

    private var statistics: some View {
        HStack(spacing: 10) {
            Picker("统计来源", selection: Binding(get: { workspace.source }, set: { source in
                DispatchQueue.main.async { workspace.setSource(source) }
            })) {
                ForEach(KeyboardStatisticsSource.allCases, id: \.self) { source in
                    Text(source.rawValue).tag(source)
                }
            }.labelsHidden().frame(width: 106)
            .help("选这台或全部 Mac 时，全部来源包含本机回放库。同一小时、同一应用的同一键位或鼠标按钮取较大次数。组合键与连发仅来自日记。")
            appMenu(history: false)
            Spacer(minLength: 0)
            if !workspace.summary.keys.isEmpty {
                KeyDetailLink { workspace.selectKeys?() }.fixedSize()
            }
            Picker("键位布局", selection: $layout) {
                ForEach(KeyboardLayoutMode.allCases) { option in Text(option.title).tag(option) }
            }
            .labelsHidden().pickerStyle(.segmented).frame(width: 132)
            SwiftUI.Toggle("鼠标", isOn: $mouse).toggleStyle(.checkbox)
        }
    }

    private func appMenu(history: Bool) -> some View {
        let apps = history ? Array(store.applications.dropFirst()) : workspace.applications
        let selected = history ? store.selectedApplications : workspace.selected
        let title = selected.count > 1 ? "\(selected.count) 个应用" : selected.first ?? "全部应用"
        return Menu {
            Button { if history { store.selectAllApplications() } else { workspace.selectApp(nil) } } label: {
                Label("全部应用", systemImage: selected.isEmpty ? "checkmark" : "square.stack.3d.up")
            }
            Divider()
            ForEach(apps, id: \.self) { name in
                Button {
                    if history { store.toggleApplicationSelection(name) } else { workspace.selectApp(name) }
                } label: {
                    if selected.contains(name) { Label(name, systemImage: "checkmark") } else { Text(name) }
                }
            }
        } label: {
            Text(title).lineLimit(1).truncationMode(.tail)
        }
        .frame(maxWidth: 130)
        .disabled(apps.isEmpty || store.isDataTransferInProgress)
        .help(history ? "按应用多选回放记录" : "按应用多选。没有应用分类的记录仅计入「全部应用」。")
    }

    private var playback: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                appMenu(history: true)
                Button(String(format: "%g×", store.playbackSpeed)) { speed = true }
                    .help("调整回放速度")
                    .popover(isPresented: $speed) {
                        VStack {
                            HStack {
                                Text(String(format: "回放速度  %.1f×", store.playbackSpeed))
                                Spacer()
                                Text("约 " + store.estimatedPlaybackDurationTitle).foregroundStyle(.secondary)
                            }
                            Slider(value: $store.playbackSpeed, in: PlaybackTiming.speedRange, step: 0.1)
                            HStack {
                                ForEach(PlaybackTiming.speedPresets, id: \.self) { value in
                                    Button("\(Int(value))×") { store.playbackSpeed = value }
                                }
                            }
                        }.padding(16).frame(width: 282)
                    }
                    .disabled(store.isPlaying || store.isPlaybackVideoExportInProgress)
                Spacer()
                if store.isPlaybackVideoExportInProgress {
                    exportProgress(store.playbackVideoExportProgress, cancel: store.cancelPlaybackVideoExport)
                } else {
                    Button { store.isPlaying ? store.stopPlayback() : store.playFilteredRecords() } label: {
                        Label(store.isPlaying ? "停止" : "播放", systemImage: store.isPlaying ? "stop.fill" : "play.fill")
                    }.buttonStyle(.borderedProminent).disabled(store.playbackRecordCount == 0)
                    Button { exporting = true } label: { Label("导出视频", systemImage: "video") }
                        .disabled(store.playbackRecordCount == 0)
                        .popover(isPresented: $exporting) {
                            PlaybackVideoExportPanel { settings in
                                exporting = false
                                if let url = DataFilePanels.choosePlaybackVideoFile(settings: settings) {
                                    store.exportPlaybackVideo(settings: settings, to: url)
                                }
                            }
                        }
                }
            }
            if store.loadingHistoryInfo || store.loadingPlayback {
                ProgressView("正在读取回放记录…").controlSize(.small).frame(maxHeight: .infinity)
            } else if store.filteredRecordCount > 0 {
                PlaybackRangeTimeline(store: store)
            } else {
                VStack(spacing: 8) {
                    Text("所选范围暂无回放记录").font(.headline)
                    Text("日记汇总只保存次数。可在「实时」录制演示，或导入 Key Diary 历史。").foregroundStyle(.secondary)
                    Button("合并导入…") { workspace.chooseImport(.merge) }
                }.frame(maxHeight: .infinity)
            }
        }.frame(height: 150).disabled(store.isDataTransferInProgress)
    }

}

private func exportProgress(_ progress: Double, cancel: @escaping () -> Void) -> some View {
    HStack {
        ProgressView(value: progress).frame(width: 96)
        Text("\(Int(100 * progress))%").monospacedDigit()
        Button("取消", action: cancel)
    }
}

private struct KeyDetailLink: NSViewRepresentable {
    let open: () -> Void
    func makeNSView(context: Context) -> NSButton { UI.link("键位明细", action: open) }
    func updateNSView(_ nsView: NSButton, context: Context) {}
}

private struct CinemaKeyboard: View {
    @ObservedObject var video: KeyboardVideoPlayer
    var body: some View {
        ThemedKeyboard {
            KeyboardStage(activeKeyDescription: nil, activeKeyCodes: [], isCapsLockEnabled: false,
                          displayMode: .cinema, layoutMode: .qwerty, isPlaying: video.isPlaying, keyCounts: [:],
                          alignsToTop: false, pixelFrame: video.pixelFrame, pixelColorMode: video.colorMode)
        }
    }
}

private struct KeyboardCinemaPane: View {
    let workspace: KeyboardWorkspace
    @ObservedObject var video: KeyboardVideoPlayer
    @State private var exporting = false

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                if video.isVideoExportInProgress {
                    Text("正在导出像素视频").foregroundStyle(.secondary)
                    Spacer()
                    exportProgress(video.videoExportProgress, cancel: video.cancelVideoExport)
                } else {
                    Menu("选片") {
                        Button("打开本地视频…") {
                            if let url = DataFilePanels.chooseKeyboardCinemaVideo() { video.loadVideo(from: url) }
                        }
                        Button("极光 · MacDiary") { video.loadDemo() }
                        if let original = workspace.keyDiaryMovie {
                            Button("Key Diary 原片") { video.loadVideo(from: original, initialColorMode: .binary) }
                        }
                    }.fixedSize()
                    Button { video.togglePlayback() } label: {
                        Image(systemName: video.isPlaying ? "pause.fill" : "play.fill")
                    }.disabled(!video.hasVideo || video.isLoading).help(video.isPlaying ? "暂停" : "播放")
                    Picker("颜色", selection: $video.colorMode) {
                        ForEach(KeyboardPixelColorMode.allCases) { mode in Text(mode.title).tag(mode) }
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 102)
                    Picker("取景", selection: $video.framingMode) {
                        ForEach(KeyboardVideoFramingMode.allCases) { mode in Text(mode.title).tag(mode) }
                    }.labelsHidden().frame(width: 78).help(video.framingMode.helpText)
                    Button { video.isInverted.toggle() } label: {
                        Image(systemName: "circle.lefthalf.filled").foregroundColor(video.isInverted ? .accentColor : .secondary)
                    }.help("反相")
                    Button { video.loops.toggle() } label: {
                        Image(systemName: "repeat").foregroundColor(video.loops ? .accentColor : .secondary)
                    }.help("循环播放")
                    Spacer(minLength: 0)
                    Button("原片") { workspace.showPreview() }.disabled(!video.hasVideo).help("打开同步原片对照窗口")
                    Button("导出视频") { exporting = true }
                        .disabled(!video.hasVideo || video.isLoading)
                        .popover(isPresented: $exporting) {
                            PlaybackVideoExportPanel { settings in
                                exporting = false
                                if let url = DataFilePanels.chooseKeyboardCinemaExportFile(settings: settings) {
                                    video.exportVideo(settings: settings, to: url)
                                }
                            }
                        }
                }
            }
            KeyboardCinemaTimeline(player: video)
        }
        .frame(height: 99)
        .alert(item: $video.exportNotice) { notice in
            Alert(title: Text(notice.title), message: Text(notice.message), dismissButton: .default(Text("好")))
        }
    }
}
