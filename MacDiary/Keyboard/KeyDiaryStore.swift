import AppKit
import Foundation
import Combine
import OSLog
import SwiftUI

struct DataTransferNotice: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let message: String
}

@MainActor
final class KeyDiaryStore: ObservableObject {
    private let defaults: UserDefaults
    private var sound: KeySoundConfiguration { .read(from: defaults) }
    private var liveSound: KeySoundPlayer?
    private var playbackSound: KeySoundPlayer?
    private var capsFeedback: Task<Void, Never>?
    private var keycapFeedback: Task<Void, Never>?
    @Published private(set) var clickedKey: UInt16?
    let database: KeyDiaryDatabase
    var historyChanged: (() -> Void)?
    private(set) var earliestRecord: Date?
    private let dataTransferService = DataTransferService()
    private let playbackVideoExporter = PlaybackVideoExporter()
    private let logger = Logger(subsystem: "com.MrSouthWall.MacDiary.Keyboard", category: "Store")
    private var filterTask: Task<Void, Never>?
    @Published private(set) var loadingPlayback = false
    private var playbackTask: Task<Void, Never>?
    private var playbackVideoExportTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var dayRolloverTask: Task<Void, Never>?
    private var pendingRecords: [KeyPressRecord] = []
    private var pendingMouseClicks: [MouseClickRecord] = []
    private var currentDayStart: Date
    private var lastFilteredTimestamp: Date?

    @Published private(set) var recordCount = 0
    @Published private(set) var mouseClickRecordCount = 0
    var hasExportableData: Bool { recordCount > 0 || mouseClickRecordCount > 0 }
    @Published private(set) var filteredRecordCount = 0
    @Published private(set) var filteredKeyCounts: [UInt16: Int] = [:]
    @Published private(set) var filteredMouseClickCounts = MouseClickCounts()
    @Published private(set) var pressesToday = 0
    @Published private(set) var clicksToday = 0
    @Published private(set) var applications: [String] = ["All apps"]
    @Published private(set) var isRecording = false
    @Published private(set) var liveAvailable = false
    @Published private(set) var activeLiveKeys: [UInt16: String] = [:]
    @Published private(set) var activeLiveMouseButtons: Set<MouseButton> = []
    @Published private(set) var isCapsLockEnabled = false
    @Published private(set) var isPlaying = false
    @Published private(set) var activePlaybackKey: String?
    @Published private(set) var activePlaybackKeyCode: UInt16?
    @Published private(set) var isDataTransferInProgress = false
    @Published private(set) var loadingHistoryInfo = false
    @Published private(set) var isPlaybackVideoExportInProgress = false
    @Published private(set) var playbackVideoExportProgress = 0.0
    @Published private(set) var playbackRecordCount = 0
    @Published private(set) var playbackTimelineStart: Date?
    @Published private(set) var playbackTimelineEnd: Date?
    @Published private(set) var playbackSelectionStart: Date?
    @Published private(set) var playbackSelectionEnd: Date?
    @Published var dataTransferNotice: DataTransferNotice?

    @Published var playbackSpeed = 1.0 {
        didSet {
            guard playbackSpeed != oldValue, playbackSpeed > 0 else { return }
            // PlaybackTiming scales every gap and the final hold by the same factor.
            estimatedPlaybackDuration *= oldValue / playbackSpeed
        }
    }
    @Published private(set) var estimatedPlaybackDuration: TimeInterval = 0
    @Published private(set) var fromDate: Date
    @Published private(set) var toDate: Date
    @Published private(set) var selectedApplications: Set<String> = [] {
        didSet {
            guard selectedApplications != oldValue else { return }
            flushPersistence()
            rebuildFilteredState()
        }
    }

    var selectsAllApplications: Bool { selectedApplications.isEmpty }

    var applicationFilterTitle: String {
        switch selectedApplications.count {
        case 0:
            return "All apps"
        case 1:
            return selectedApplications.first ?? "All apps"
        default:
            return L10n.format("%lld 个 App", Int64(selectedApplications.count))
        }
    }

    var selectedDateRangeTitle: String {
        let first = fromDate == Date(timeIntervalSince1970: 0) ? earliestRecord ?? fromDate : fromDate
        let start = Fmt.date(first, "yyyy.MM.dd")
        let end = Fmt.date(toDate, "yyyy.MM.dd")
        return start == end ? start : "\(start)–\(end)"
    }

    var isFullPlaybackRangeSelected: Bool {
        playbackSelectionStart == playbackTimelineStart &&
        playbackSelectionEnd == playbackTimelineEnd
    }

    var playbackSelectionStartFraction: Double {
        playbackFraction(for: playbackSelectionStart, fallback: 0)
    }

    var playbackSelectionEndFraction: Double {
        playbackFraction(for: playbackSelectionEnd, fallback: 1)
    }

    var playbackExportRangeTitle: String {
        guard let start = playbackSelectionStart, let end = playbackSelectionEnd else {
            return selectedDateRangeTitle
        }
        return "\(selectedDateRangeTitle) · \(playbackDateTitle(start, relativeTo: end))–\(playbackDateTitle(end, relativeTo: start))"
    }

    var estimatedPlaybackDurationTitle: String {
        guard playbackRecordCount > 0 else { return "--" }

        let seconds = max(Int(estimatedPlaybackDuration.rounded(.up)), 1)
        if seconds < 60 { return L10n.format("%lld 秒", Int64(seconds)) }

        let minutes = seconds / 60
        let remainingSeconds = seconds % 60
        if minutes < 60 {
            return remainingSeconds == 0
                ? L10n.format("%lld 分钟", Int64(minutes))
                : L10n.format("%lld分 %lld秒", Int64(minutes), Int64(remainingSeconds))
        }

        let hours = minutes / 60
        let remainingMinutes = minutes % 60
        return remainingMinutes == 0
            ? L10n.format("%lld 小时", Int64(hours))
            : L10n.format("%lld小时 %lld分", Int64(hours), Int64(remainingMinutes))
    }

    init(database: KeyDiaryDatabase? = nil, now: Date = .now, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var startupError: Error?
        if let database {
            self.database = database
        } else {
            do {
                self.database = try KeyDiaryDatabase()
            } catch {
                startupError = error
                self.database = try! KeyDiaryDatabase(inMemory: true)
            }
        }

        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: now)
        currentDayStart = dayStart
        fromDate = dayStart
        toDate = Self.endOfDay(containing: now, calendar: calendar)

        rebuildDerivedState(now: now)
        scheduleDayRollover(from: now)
        if let startupError {
            dataTransferNotice = DataTransferNotice(
                title: L10n.text("本地数据库不可用"),
                message: L10n.format(
                    "本次运行将使用临时内存存储。%@",
                    startupError.localizedDescription
                )
            )
        }
    }

    // MacDiary owns the only event source. Ordinary samples are never replay data.
    func setLiveAvailable(_ available: Bool) {
        clearKeyFeedback()
        activeLiveMouseButtons.removeAll()
        liveAvailable = available
        isCapsLockEnabled = available && CGEventSource.flagsState(.combinedSessionState).contains(.maskAlphaShift)
        if !available { stopRecording() }
    }

    private func clearKeyFeedback() {
        capsFeedback?.cancel()
        keycapFeedback?.cancel()
        clickedKey = nil
        activeLiveKeys.removeAll()
        liveSound?.stopAllSounds()
    }

    func endLocalPreview() {
        guard !liveAvailable else { return }
        clearKeyFeedback()
        isCapsLockEnabled = false
    }

    // Only the focused live pane calls this. It never feeds statistics or recordings.
    func previewLocalKey(_ code: UInt16, phase: KeyCodeResolver.KeyEventPhase, caps: Bool) {
        guard !liveAvailable else { return }
        showKey(code, phase: phase, caps: caps)
    }

    // Keep virtual clicks separate from held physical keys, even during a recording.
    func clickKeycap(_ code: UInt16) {
        keycapFeedback?.cancel()
        clickedKey = code
        playPress(code)
        keycapFeedback = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled, let self else { return }
            self.clickedKey = nil
            self.liveSound?.playRelease(keyCode: code, configuration: self.sound)
        }
    }

    private func playPress(_ code: UInt16) {
        let config = sound
        guard config.isEnabled, config.volume > 0 else { return }
        if liveSound == nil { liveSound = KeySoundPlayer() }
        liveSound?.play(keyCode: code, style: config.style, volume: config.volume)
    }

    private func showKey(_ code: UInt16, phase: KeyCodeResolver.KeyEventPhase, caps: Bool) {
        if caps != isCapsLockEnabled { isCapsLockEnabled = caps }
        if phase == .up {
            if activeLiveKeys.removeValue(forKey: code) != nil {
                liveSound?.playRelease(keyCode: code, configuration: sound)
            }
            return
        }
        if activeLiveKeys[code] == nil { activeLiveKeys[code] = KeyCodeResolver.label(for: code) }
        if phase == .down { playPress(code) }
        if code == 57 {
            capsFeedback?.cancel()
            capsFeedback = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard !Task.isCancelled, let self else { return }
                self.showKey(code, phase: .up, caps: self.isCapsLockEnabled)
            }
        }
    }

    func startRecording() {
        guard liveAvailable, !isDataTransferInProgress, !isPlaybackVideoExportInProgress, !loadingHistoryInfo else { return }
        stopPlayback()
        filterTask?.cancel()
        isRecording = true
    }

    func stopRecording() {
        let refresh = isRecording && loadingPlayback
        if isRecording { isRecording = false }
        flushPersistence()
        if refresh { rebuildFilteredState() }
    }

    func receive(_ input: KeyboardInput, app: String?, bundleID: String?, at date: Date = Date()) {
        guard liveAvailable else { return }
        switch input {
        case .key(let code, let phase, let caps):
            showKey(code, phase: phase, caps: caps)
            guard phase.shouldRecord, isRecording, !isDataTransferInProgress else { return }
            append(KeyPressRecord(timestamp: date, keyCode: code, key: KeyCodeResolver.label(for: code),
                                  applicationName: app ?? "Unknown app", bundleIdentifier: bundleID))
        case .mouse(let button, let down):
            if down { activeLiveMouseButtons.insert(button) } else { activeLiveMouseButtons.remove(button) }
            guard down, isRecording, !isDataTransferInProgress else { return }
            append(MouseClickRecord(timestamp: date, button: button,
                                    applicationName: app ?? "Unknown app", bundleIdentifier: bundleID))
        }
    }

    func previewKeySound(styleRawValue: String, volume: Double) {
        if liveSound == nil { liveSound = KeySoundPlayer() }
        liveSound?.preview(keyCode: 0, style: KeySoundStyle(rawValue: styleRawValue)
            ?? KeySoundPreferences.defaultStyle, volume: volume)
    }

    func prepareForTermination() {
        playbackVideoExportTask?.cancel()
        stopPlayback()
        setLiveAvailable(false)
        filterTask?.cancel()
        database.checkpoint()
        dayRolloverTask?.cancel()
    }

    func clearAllRecords() {
        guard !isDataTransferInProgress, !isPlaybackVideoExportInProgress, !loadingHistoryInfo else { return }
        stopRecording()
        stopPlayback()
        saveTask?.cancel()
        saveTask = nil
        pendingRecords.removeAll(keepingCapacity: false)
        pendingMouseClicks.removeAll(keepingCapacity: false)
        do {
            try database.deleteAll()
            selectedApplications = []
            rebuildDerivedState()
            historyChanged?()
        } catch {
            present(error: error, title: "无法清除数据")
        }
    }

    func selectAllApplications() {
        selectedApplications = []
    }

    func toggleApplicationSelection(_ application: String) {
        guard application != "All apps" else {
            selectAllApplications()
            return
        }

        var selection = selectedApplications
        if selection.contains(application) {
            selection.remove(application)
        } else {
            selection.insert(application)
        }
        selectedApplications = selection
    }

    func isApplicationSelected(_ application: String) -> Bool {
        application == "All apps"
            ? selectsAllApplications
            : selectedApplications.contains(application)
    }

    func dataEditorPage(
        query: DataEditorQuery,
        limit: Int,
        offset: Int
    ) throws -> DataEditorPage {
        flushPersistence()
        return try database.editorPage(query: query, limit: limit, offset: offset)
    }

    func keyPressRecordCount(from: Date?, to: Date?) throws -> Int {
        flushPersistence()
        return try database.count(query: dateRangeQuery(from: from, to: to))
    }

    @discardableResult
    func deleteRecords(ids: Set<UUID>) throws -> Int {
        guard !ids.isEmpty else { return 0 }
        guard !isDataTransferInProgress, !isPlaybackVideoExportInProgress, !loadingHistoryInfo else {
            throw DataEditorError.operationInProgress
        }
        stopPlayback()
        flushPersistence()
        let deleted = try database.delete(ids: ids)
        rebuildDerivedState()
        if deleted > 0 { historyChanged?() }
        return deleted
    }

    @discardableResult
    func deleteKeyPressRecords(from: Date?, to: Date?) throws -> Int {
        guard !isDataTransferInProgress, !isPlaybackVideoExportInProgress, !loadingHistoryInfo else {
            throw DataEditorError.operationInProgress
        }
        stopPlayback()
        flushPersistence()
        let deleted = try database.deleteKeyPresses(query: dateRangeQuery(from: from, to: to))
        rebuildDerivedState()
        if deleted > 0 { historyChanged?() }
        return deleted
    }

    func selectRange(_ range: DateInterval) {
        let end = range.end.addingTimeInterval(-0.001)
        guard range.start != fromDate || end != toDate else { return }
        flushPersistence()
        fromDate = range.start
        toDate = end
        if !isDataTransferInProgress { rebuildFilteredState() }
    }

    func refreshDateDependentState(now: Date = .now) {
        let calendar = Calendar.current
        let newDayStart = calendar.startOfDay(for: now)
        guard newDayStart != currentDayStart else { return }

        currentDayStart = newDayStart
        rebuildTodayCount(now: now)
        scheduleDayRollover(from: now)
    }

    func playbackDate(at fraction: Double) -> Date? {
        guard let start = playbackTimelineStart, let end = playbackTimelineEnd else { return nil }
        let span = end.timeIntervalSince(start)
        guard span > 0 else { return start }
        return start.addingTimeInterval(span * min(max(fraction, 0), 1))
    }

    func setPlaybackRange(startFraction: Double, endFraction: Double) {
        guard playbackTimelineStart != nil, playbackTimelineEnd != nil else { return }
        let lower = min(max(min(startFraction, endFraction), 0), 1)
        let upper = min(max(max(startFraction, endFraction), 0), 1)
        guard let start = playbackDate(at: lower), let end = playbackDate(at: upper) else { return }
        guard start != playbackSelectionStart || end != playbackSelectionEnd else { return }

        stopPlayback()
        playbackSelectionStart = start
        playbackSelectionEnd = end
        rebuildEstimatedPlaybackDuration()
    }

    func resetPlaybackRange() {
        guard !isFullPlaybackRangeSelected else { return }
        stopPlayback()
        playbackSelectionStart = playbackTimelineStart
        playbackSelectionEnd = playbackTimelineEnd
        rebuildEstimatedPlaybackDuration()
    }

    func playFilteredRecords() {
        guard playbackRecordCount > 0, !isPlaybackVideoExportInProgress, !isDataTransferInProgress else { return }

        stopPlayback()
        flushPersistence()
        if KeySoundConfiguration.current.isEnabled && playbackSound == nil { playbackSound = KeySoundPlayer() }
        playbackSound?.resetSequence()
        let query = currentPlaybackQuery
        isPlaying = true
        playbackTask = Task { [weak self] in
            guard let self else { return }
            var cursor: KeyPressRecordCursor?
            var previousTimestamp: Date?

            while !Task.isCancelled {
                let records: [KeyPressRecord]
                do {
                    records = try self.database.records(query: query, after: cursor, limit: 1_000)
                } catch {
                    self.present(error: error, title: "无法读取回放数据")
                    break
                }
                guard !records.isEmpty else { break }

                for record in records {
                    guard !Task.isCancelled else { return }
                    let previous = previousTimestamp ?? record.timestamp
                    let delay = self.playbackDelay(from: previous, to: record.timestamp)
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    guard !Task.isCancelled else { return }
                    withAnimation(.spring(response: 0.18, dampingFraction: 0.62)) {
                        self.activePlaybackKey = record.key
                        self.activePlaybackKeyCode = record.keyCode
                    }
                    if KeySoundConfiguration.current.isEnabled {
                        if self.playbackSound == nil { self.playbackSound = KeySoundPlayer() }
                        self.playbackSound?.playUsingPreferences(keyCode: record.keyCode)
                    }
                    previousTimestamp = record.timestamp
                }

                guard let last = records.last else { break }
                cursor = KeyPressRecordCursor(
                    timestampMilliseconds: Self.milliseconds(from: last.timestamp),
                    id: last.id
                )
            }

            let finalHold = PlaybackTiming.finalKeyHold(at: self.playbackSpeed)
            try? await Task.sleep(nanoseconds: UInt64(finalHold * 1_000_000_000))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.14)) {
                self.activePlaybackKey = nil
                self.activePlaybackKeyCode = nil
            }
            self.isPlaying = false
        }
    }

    func stopPlayback() {
        playbackTask?.cancel()
        playbackTask = nil
        playbackSound?.stopAllSounds()
        isPlaying = false
        activePlaybackKey = nil
        activePlaybackKeyCode = nil
    }

    func stopPlaybackSounds() {
        liveSound?.stopAllSounds()
        playbackSound?.stopAllSounds()
    }

    func exportPlaybackVideo(settings: PlaybackVideoSettings, to url: URL) {
        guard playbackRecordCount > 0,
              !isPlaybackVideoExportInProgress,
              !isDataTransferInProgress else { return }

        stopPlayback()
        flushPersistence()
        isPlaybackVideoExportInProgress = true
        playbackVideoExportProgress = 0

        let database = database
        let query = currentPlaybackQuery
        let speed = playbackSpeed
        let dateRangeTitle = playbackExportRangeTitle
        let applicationTitle = applicationFilterTitle
        let keySoundConfiguration = KeySoundConfiguration.current
        let exporter = playbackVideoExporter

        playbackVideoExportTask = Task { [weak self] in
            guard let self else { return }
            do {
                let loadTask = Task.detached {
                    try Self.loadRecords(database: database, query: query)
                }
                let records = try await withTaskCancellationHandler {
                    try await loadTask.value
                } onCancel: {
                    loadTask.cancel()
                }
                try Task.checkCancellation()
                try await exporter.export(
                    records: records,
                    speed: speed,
                    dateRangeTitle: dateRangeTitle,
                    applicationTitle: applicationTitle,
                    settings: settings,
                    keySoundConfiguration: keySoundConfiguration,
                    to: url
                ) { [weak self] progress in
                    self?.playbackVideoExportProgress = progress
                }
                self.dataTransferNotice = DataTransferNotice(
                    title: L10n.text("视频已导出"),
                    message: L10n.format(
                        "已录制 %@ 次按键的 %@ 回放视频。",
                        records.count.formatted(),
                        settings.shortTitle
                    )
                )
            } catch is CancellationError {
                self.dataTransferNotice = DataTransferNotice(
                    title: L10n.text("已取消录制"),
                    message: L10n.text("未完成的视频文件已移除。")
                )
            } catch {
                self.present(error: error, title: "视频导出失败")
            }
            self.isPlaybackVideoExportInProgress = false
            self.playbackVideoExportProgress = 0
            self.playbackVideoExportTask = nil
        }
    }

    func cancelPlaybackVideoExport() {
        playbackVideoExportTask?.cancel()
    }

    func exportData(format: DataTransferFormat, to url: URL) {
        guard !isDataTransferInProgress, !isPlaybackVideoExportInProgress else { return }
        stopRecording()
        isDataTransferInProgress = true
        let database = database
        let service = dataTransferService

        Task {
            let result = await Task.detached {
                Result { try service.export(format: format, to: url, database: database) }
            }.value
            self.isDataTransferInProgress = false
            switch result {
            case .success(let report):
                self.dataTransferNotice = DataTransferNotice(
                    title: L10n.text("导出完成"),
                    message: L10n.format(
                        "已将 %@ 条记录导出为 %@。",
                        report.exported.formatted(),
                        format.title
                    )
                )
            case .failure(let error):
                self.present(error: error, title: "导出失败")
            }
        }
    }

    func importData(from sources: [KeyDiarySource], mode: DataImportMode, onSuccess: (() -> Void)? = nil) {
        guard !sources.isEmpty, !loadingHistoryInfo, !isDataTransferInProgress, !isPlaybackVideoExportInProgress else { return }
        stopPlayback()
        stopRecording()
        isDataTransferInProgress = true
        let database = database
        let service = dataTransferService

        Task {
            let result: Result<(DataImportResult, URL?), Error> = await Task.detached {
                Result {
                    let backupURL = mode == .replace
                        ? try service.createPreReplacementBackup(database: database)
                        : nil
                    let report = try service.importRecords(from: sources, mode: mode, database: database)
                    return (report, backupURL)
                }
            }.value
            if case .success = result { self.selectedApplications = [] }
            let info = await Task.detached { Result { try HistoryInfo(database) } }.value
            self.isDataTransferInProgress = false
            self.applyHistoryInfo(info, now: .now)

            switch result {
            case .success(let payload):
                let (report, backupURL) = payload
                if let onSuccess { onSuccess() } else { self.historyChanged?() }
                let summary = "共读取 \(report.total.formatted()) 条，新增 \(report.inserted.formatted()) 条，跳过 \(report.duplicates.formatted()) 条重复记录。"
                let totals = "回放库现有 \(self.recordCount.formatted()) 次按键和 \(self.mouseClickRecordCount.formatted()) 次点击。"
                let backupText = backupURL == nil ? "" : "\n替换前的数据已自动备份为 JSON。"
                self.dataTransferNotice = DataTransferNotice(
                    title: report.inserted == 0 && report.duplicates > 0 ? "所有记录均已存在" : "导入完成",
                    message: summary + "\n" + totals + backupText
                )
            case .failure(let error):
                self.present(error: error, title: "导入失败")
            }
        }
    }

    var activeLiveKeyCodes: Set<UInt16> {
        var codes = Set(activeLiveKeys.keys)
        if let clickedKey { codes.insert(clickedKey) }
        return codes
    }

    var activeLiveKeySummary: String? {
        if let clickedKey { return KeyCodeResolver.label(for: clickedKey) }
        guard !activeLiveKeys.isEmpty else { return nil }
        return activeLiveKeys
            .sorted { $0.key < $1.key }
            .map(\.value)
            .joined(separator: " + ")
    }

    private func append(_ record: KeyPressRecord) {
        refreshDateDependentState(now: record.timestamp)
        pendingRecords.append(record)
        recordCount += 1
        addToDerivedState(record, now: record.timestamp)
        scheduleSave()
    }

    private func append(_ record: MouseClickRecord) {
        refreshDateDependentState(now: record.timestamp)
        pendingMouseClicks.append(record)
        earliestRecord = min(earliestRecord ?? record.timestamp, record.timestamp)
        mouseClickRecordCount += 1
        addApplicationIfNeeded(record.applicationName)

        let nextDay = Calendar.current.date(byAdding: .day, value: 1, to: currentDayStart)
            ?? record.timestamp
        if record.timestamp >= currentDayStart && record.timestamp < nextDay {
            clicksToday += 1
        }
        if matchesCurrentFilter(record) {
            filteredMouseClickCounts[record.button] += 1
        }
        scheduleSave()
    }

    private func addToDerivedState(_ record: KeyPressRecord, now: Date) {
        earliestRecord = min(earliestRecord ?? record.timestamp, record.timestamp)
        addApplicationIfNeeded(record.applicationName)

        let nextDay = Calendar.current.date(byAdding: .day, value: 1, to: currentDayStart) ?? now
        if record.timestamp >= currentDayStart && record.timestamp < nextDay {
            pressesToday += 1
        }

        guard matchesCurrentFilter(record) else { return }
        let selectedFullRange = isFullPlaybackRangeSelected
        filteredRecordCount += 1
        filteredKeyCounts[record.keyCode, default: 0] += 1
        let previousTimestamp = lastFilteredTimestamp ?? record.timestamp
        if filteredRecordCount == 1 {
            playbackTimelineStart = record.timestamp
            playbackTimelineEnd = record.timestamp
            playbackSelectionStart = record.timestamp
            playbackSelectionEnd = record.timestamp
            playbackRecordCount = 1
            estimatedPlaybackDuration = playbackDelay(from: record.timestamp, to: record.timestamp)
                + PlaybackTiming.finalKeyHold(at: playbackSpeed)
        } else {
            playbackTimelineStart = min(playbackTimelineStart ?? record.timestamp, record.timestamp)
            playbackTimelineEnd = max(playbackTimelineEnd ?? record.timestamp, record.timestamp)
            if selectedFullRange {
                playbackSelectionStart = playbackTimelineStart
                playbackSelectionEnd = playbackTimelineEnd
                playbackRecordCount += 1
                estimatedPlaybackDuration += playbackDelay(from: previousTimestamp, to: record.timestamp)
            }
        }
        lastFilteredTimestamp = record.timestamp
    }

    private struct HistoryInfo: Sendable {
        let keys: Int
        let clicks: Int
        let earliest: Date?
        let apps: [String]

        nonisolated init(_ reader: KeyDiaryDatabase) throws {
            keys = try reader.count()
            clicks = try reader.mouseClickCount()
            earliest = try reader.earliestTimestamp()
            apps = try reader.applicationNames()
        }
    }

    private func rebuildDerivedState(now: Date = .now) {
        let database = database
        if database.largeOnDiskHistory {
            // Indexed MIN is cheap. Keep the playback header usable while the
            // counts and application list load on an independent connection.
            earliestRecord = try? database.earliestTimestamp()
            loadingHistoryInfo = true
            filterTask?.cancel()
            playbackRecordCount = 0
            Task { [weak self] in
                let result = await Task.detached(priority: .userInitiated) {
                    Result { try HistoryInfo(database.snapshotReader()) }
                }.value
                self?.applyHistoryInfo(result, now: now)
            }
        } else {
            applyHistoryInfo(Result { try HistoryInfo(database) }, now: now)
        }
    }

    private func applyHistoryInfo(_ result: Result<HistoryInfo, Error>, now: Date) {
        do {
            let info = try result.get()
            recordCount = info.keys
            mouseClickRecordCount = info.clicks
            earliestRecord = info.earliest
            applications = ["All apps"] + info.apps
            let availableApplications = Set(applications.dropFirst())
            let validSelection = selectedApplications.intersection(availableApplications)
            if validSelection != selectedApplications {
                selectedApplications = validSelection
            }
            rebuildTodayCount(now: now)
            if loadingHistoryInfo { loadingHistoryInfo = false }
            rebuildFilteredState()
        } catch {
            loadingHistoryInfo = false
            loadingPlayback = false
            present(error: error, title: "无法读取本地数据")
        }
    }

    private func rebuildTodayCount(now: Date) {
        let calendar = Calendar.current
        currentDayStart = calendar.startOfDay(for: now)
        let nextDay = calendar.date(byAdding: .day, value: 1, to: currentDayStart) ?? .distantFuture
        let query = KeyDiaryRecordQuery(
            fromDate: currentDayStart,
            toDate: nextDay.addingTimeInterval(-0.001),
            applicationNames: nil
        )
        pressesToday = (try? database.count(query: query)) ?? 0
        clicksToday = (try? database.mouseClickCount(query: query)) ?? 0
    }

    private struct PlaybackFilter: Sendable {
        let metrics: PlaybackMetrics
        var keys = [UInt16: Int]()
        var clicks = MouseClickCounts()
    }

    private func rebuildFilteredState() {
        guard !isDataTransferInProgress, !loadingHistoryInfo else { return }
        stopPlayback()
        loadPlaybackFilter(selectionOnly: false)
    }

    private func loadPlaybackFilter(selectionOnly: Bool) {
        filterTask?.cancel()
        let query = selectionOnly ? currentPlaybackQuery : currentQuery
        let speed = playbackSpeed
        let database = database
        let load: @Sendable (KeyDiaryDatabase) throws -> PlaybackFilter = { reader in
            var data = PlaybackFilter(metrics: try reader.playbackMetrics(query: query, speed: speed))
            if !selectionOnly {
                try Task.checkCancellation()
                data.keys = try reader.keyCounts(query: query)
                try Task.checkCancellation()
                data.clicks = try reader.mouseClickCounts(query: query)
            }
            return data
        }
        if recordCount + mouseClickRecordCount <= 50_000 {
            applyFilter(Result { try load(database) }, speed: speed, selectionOnly: selectionOnly)
            return
        }
        loadingPlayback = true
        playbackRecordCount = 0
        filterTask = Task.detached(priority: .userInitiated) { [weak self] in
            let result = Result { try load(database.snapshotReader()) }
            guard !Task.isCancelled else { return }
            await self?.applyFilter(result, speed: speed, selectionOnly: selectionOnly)
        }
    }

    private func applyFilter(_ result: Result<PlaybackFilter, Error>, speed: Double, selectionOnly: Bool) {
        guard !Task.isCancelled else { return }
        loadingPlayback = false
        filterTask = nil
        do {
            let data = try result.get()
            let metrics = data.metrics
            playbackRecordCount = metrics.count
            estimatedPlaybackDuration = metrics.duration * speed / playbackSpeed
            guard !selectionOnly else { return }
            filteredKeyCounts = data.keys
            filteredMouseClickCounts = data.clicks
            filteredRecordCount = metrics.count
            playbackTimelineStart = metrics.firstTimestamp
            playbackTimelineEnd = metrics.lastTimestamp
            playbackSelectionStart = metrics.firstTimestamp
            playbackSelectionEnd = metrics.lastTimestamp
            lastFilteredTimestamp = metrics.lastTimestamp
        } catch {
            playbackRecordCount = 0
            estimatedPlaybackDuration = 0
            present(error: error, title: "无法筛选本地数据")
            guard !selectionOnly else { return }
            filteredRecordCount = 0
            filteredKeyCounts = [:]
            filteredMouseClickCounts = MouseClickCounts()
            playbackTimelineStart = nil
            playbackTimelineEnd = nil
            playbackSelectionStart = nil
            playbackSelectionEnd = nil
            lastFilteredTimestamp = nil
        }
    }

    private var currentQuery: KeyDiaryRecordQuery {
        KeyDiaryRecordQuery(
            fromDate: fromDate,
            toDate: toDate,
            applicationNames: selectedApplications.isEmpty ? nil : selectedApplications.sorted()
        )
    }

    private func dateRangeQuery(from: Date?, to: Date?) -> KeyDiaryRecordQuery {
        KeyDiaryRecordQuery(
            fromDate: from.map { date in to.map { min(date, $0) } ?? date },
            toDate: to.map { date in from.map { max(date, $0) } ?? date },
            applicationNames: nil
        )
    }

    private var currentPlaybackQuery: KeyDiaryRecordQuery {
        KeyDiaryRecordQuery(
            fromDate: playbackSelectionStart ?? fromDate,
            toDate: playbackSelectionEnd ?? toDate,
            applicationNames: selectedApplications.isEmpty ? nil : selectedApplications.sorted()
        )
    }

    private func matchesCurrentFilter(_ record: KeyPressRecord) -> Bool {
        record.timestamp >= fromDate &&
        record.timestamp <= toDate &&
        (selectedApplications.isEmpty || selectedApplications.contains(record.applicationName))
    }

    private func matchesCurrentFilter(_ record: MouseClickRecord) -> Bool {
        record.timestamp >= fromDate &&
        record.timestamp <= toDate &&
        (selectedApplications.isEmpty || selectedApplications.contains(record.applicationName))
    }

    private func addApplicationIfNeeded(_ applicationName: String) {
        guard !applications.contains(applicationName) else { return }
        applications.append(applicationName)
        applications.sort {
            if $0 == "All apps" { return true }
            if $1 == "All apps" { return false }
            return $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
    }

    private func playbackDelay(from previous: Date, to current: Date) -> TimeInterval {
        PlaybackTiming.delay(from: previous, to: current, speed: playbackSpeed)
    }

    nonisolated private static func loadRecords(
        database: KeyDiaryDatabase,
        query: KeyDiaryRecordQuery
    ) throws -> [KeyPressRecord] {
        var allRecords: [KeyPressRecord] = []
        var cursor: KeyPressRecordCursor?

        while !Task.isCancelled {
            let records = try database.records(query: query, after: cursor, limit: 5_000)
            guard !records.isEmpty else { break }
            allRecords.append(contentsOf: records)
            guard let last = records.last else { break }
            cursor = KeyPressRecordCursor(
                timestampMilliseconds: milliseconds(from: last.timestamp),
                id: last.id
            )
        }

        try Task.checkCancellation()
        return allRecords
    }

    private func rebuildEstimatedPlaybackDuration() {
        guard !isDataTransferInProgress else { return }
        loadPlaybackFilter(selectionOnly: true)
    }

    private func playbackFraction(for date: Date?, fallback: Double) -> Double {
        guard let date, let start = playbackTimelineStart, let end = playbackTimelineEnd else {
            return fallback
        }
        let span = end.timeIntervalSince(start)
        guard span > 0 else { return fallback }
        return min(max(date.timeIntervalSince(start) / span, 0), 1)
    }

    private func playbackDateTitle(_ date: Date, relativeTo otherDate: Date) -> String {
        if Calendar.current.isDate(date, inSameDayAs: otherDate) {
            return date.formatted(.dateTime.hour().minute().second())
        }
        return date.formatted(.dateTime.month().day().hour().minute())
    }

    private func scheduleSave() {
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled, let self else { return }
            let keyPressBatch = self.pendingRecords
            let mouseClickBatch = self.pendingMouseClicks
            self.pendingRecords.removeAll(keepingCapacity: true)
            self.pendingMouseClicks.removeAll(keepingCapacity: true)
            self.saveTask = nil
            self.database.insertInputsAsync(
                keyPresses: keyPressBatch,
                mouseClicks: mouseClickBatch
            ) { [weak self] result in
                guard case .failure(let error) = result else { return }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.pendingRecords.insert(contentsOf: keyPressBatch, at: 0)
                    self.pendingMouseClicks.insert(contentsOf: mouseClickBatch, at: 0)
                    self.logger.error(
                        "Unable to persist input events: \(error.localizedDescription, privacy: .public)"
                    )
                    self.scheduleSave()
                }
            }
        }
    }

    private func persistPendingRecords() {
        guard !pendingRecords.isEmpty || !pendingMouseClicks.isEmpty else { return }
        let keyPressBatch = pendingRecords
        let mouseClickBatch = pendingMouseClicks
        pendingRecords.removeAll(keepingCapacity: true)
        pendingMouseClicks.removeAll(keepingCapacity: true)
        do {
            try database.insertInputs(
                keyPresses: keyPressBatch,
                mouseClicks: mouseClickBatch
            )
        } catch {
            present(error: error, title: "回放记录尚未保存")
            pendingRecords.insert(contentsOf: keyPressBatch, at: 0)
            pendingMouseClicks.insert(contentsOf: mouseClickBatch, at: 0)
            logger.error("Unable to persist input events: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func flushPersistence() {
        saveTask?.cancel()
        saveTask = nil
        persistPendingRecords()
    }

    private func scheduleDayRollover(from now: Date) {
        dayRolloverTask?.cancel()
        let calendar = Calendar.current
        let nextDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
            ?? now.addingTimeInterval(86_400)
        let nanoseconds = UInt64(max(nextDay.timeIntervalSince(now), 1) * 1_000_000_000)
        dayRolloverTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            self?.refreshDateDependentState()
        }
    }

    private func present(error: Error, title: String) {
        dataTransferNotice = DataTransferNotice(
            title: L10n.text(title),
            message: error.localizedDescription
        )
    }

    private static func endOfDay(containing date: Date, calendar: Calendar = .current) -> Date {
        calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: date))?
            .addingTimeInterval(-0.001) ?? date
    }

    nonisolated private static func milliseconds(from date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1_000).rounded())
    }
}
