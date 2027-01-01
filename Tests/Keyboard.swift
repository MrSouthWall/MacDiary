import AppKit
import AVFoundation

extension Checks {
    @MainActor static func keyboardChecks() throws {
        let start = cal.startOfDay(for: now)
        let next = cal.date(byAdding: .day, value: 1, to: start)!
        var input = Activity()
        input.countKey(0, isRepeat: false, isShortcut: true, app: "Mail")
        input.countKey(0, isRepeat: true, isShortcut: false, app: "Mail")
        input.countKey(1, isRepeat: false, isShortcut: false, app: "Notes")
        input.countKey(2, isRepeat: false, isShortcut: false)
        let sample = Frame(machine: "test", date: start, stats: input.stats, keys: input.keys,
                           keyboardByApp: input.keyboardByApp)
        let summary = Frame.total([sample, sample]).summary()
        precondition(summary.keys == ["0": 2, "1": 2, "2": 2])
        precondition(summary.keyboardSummary(for: ["Mail"]) == KeyboardSummary(keys: ["0": 2], shortcuts: 2, repeats: 2))
        precondition(summary.keyboardSummary(for: ["Mail", "Notes"]).keys == ["0": 2, "1": 2])
        let old = Frame(machine: "test", date: now)
        let oldData = try JSONEncoder().encode(old)
        let decoded = try JSONDecoder().decode(Frame.self, from: oldData)
        precondition(decoded.keyboardByApp == nil)
        let diary = try DiaryStore(folder: temp.appendingPathComponent("counts"))
        try diary.save([sample])
        let report = try diary.report(.init(start: start, end: next), machine: "test", section: .keyboard)
        precondition(report.total.keyboardByApp == input.keyboardByApp)
        precondition(KeyCodeResolver.label(for: 0) == "A" && KeyCodeResolver.label(for: 55) == "⌘")
        precondition(KeyboardLayoutMode.alphabetical.letterRows.flatMap { $0 } == Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ"))
        precondition(KeySoundStyle.mechanicalStyles.count == 13 && KeySoundStyle.pianoStyles.count == 3)
        precondition(KeyboardPixelFrame.blank.pixels.count == 14 * 6)
        let day = start.addingTimeInterval(100)
        let url = temp.appendingPathComponent("mockKeyDiary/key-diary.sqlite")
        let database = try KeyDiaryDatabase(databaseURL: url)
        let store = KeyDiaryStore(database: database)
        defer { store.prepareForTermination() }
        store.startRecording()
        precondition(!store.isRecording)
        store.setLiveAvailable(true)
        store.receive(.key(0, .down, caps: false), app: "Notes", bundleID: nil, at: day)
        store.receive(.key(55, .down, caps: false), app: "Notes", bundleID: nil, at: day)
        precondition(store.activeLiveKeyCodes == [0, 55] && store.recordCount == 0)
        store.receive(.key(0, .up, caps: false), app: "Notes", bundleID: nil, at: day)
        precondition(store.activeLiveKeyCodes == [55])
        store.startRecording()
        for (index, name) in ["Notes", "Mail", "Notes", "=测试, \"文稿\""].enumerated() {
            store.receive(.key(UInt16(index), .down, caps: false), app: name, bundleID: "example.bundle",
                          at: day.addingTimeInterval(Double(index)))
        }
        store.receive(.mouse(.left, down: true), app: "Mail", bundleID: "example.bundle", at: day)
        store.receive(.mouse(.left, down: false), app: "Mail", bundleID: "example.bundle", at: day)
        store.receive(.mouse(.right, down: true), app: "Notes", bundleID: nil, at: day)
        store.setLiveAvailable(false)
        precondition(!store.isRecording && store.activeLiveKeyCodes.isEmpty && store.activeLiveMouseButtons.isEmpty)
        precondition(store.recordCount == 4 && store.mouseClickRecordCount == 2)
        store.toggleApplicationSelection("Notes")
        precondition(store.filteredKeyCounts == [0: 1, 2: 1] && store.filteredMouseClickCounts.right == 1)
        store.toggleApplicationSelection("Mail")
        precondition(store.filteredRecordCount == 3 && store.filteredMouseClickCounts.total == 2)
        store.selectAllApplications()
        let duration = store.estimatedPlaybackDuration
        store.playbackSpeed = 4
        precondition(abs(store.estimatedPlaybackDuration * 4 - duration) < 0.0001)
        store.setPlaybackRange(startFraction: 0.2, endFraction: 0.8)
        precondition(store.playbackRecordCount == 2)
        store.selectRange(.init(start: next, duration: 60))
        precondition(store.filteredRecordCount == 0 && store.filteredMouseClickCounts.total == 0)
        store.selectRange(.init(start: start, end: next))
        let service = DataTransferService()
        let all = try database.records(query: .all, after: nil, limit: 10)
        let original = try KeyDiaryDatabase(inMemory: true)
        let imported = try service.importRecords(from: url, mode: .merge, database: original)
        let again = try service.importRecords(from: url, mode: .merge, database: original)
        precondition(imported.inserted == 6 && again.duplicates == 6)
        let sourceCount = try database.count()
        precondition(sourceCount == 4)
        let legacyURL = temp.appendingPathComponent("key-presses.json")
        try JSONEncoder().encode(all).write(to: legacyURL)
        let legacy = try service.importRecords(from: legacyURL, mode: .merge, database: original)
        precondition(legacy.duplicates == 4)
        for format in DataTransferFormat.allCases {
            let file = temp.appendingPathComponent("键盘 1.\(format.filenameExtension)")
            try Data("previous".utf8).write(to: file)
            let backup = try service.export(format: format, to: file, database: database)
            precondition(backup.exported == 6)
            let copy = try KeyDiaryDatabase(inMemory: true)
            let restored = try service.importRecords(from: file, mode: .replace, database: copy)
            let duplicate = try service.importRecords(from: file, mode: .merge, database: copy)
            let records = try copy.records(query: .all, after: nil, limit: 10)
            let clicks = try copy.mouseClickCounts(query: .all)
            precondition(restored.inserted == 6 && duplicate.duplicates == 6 && records == all)
            precondition(clicks.left == 1 && clicks.right == 1)
        }
        let invalid = temp.appendingPathComponent("broken.csv")
        try "id,timestamp,keyCode,key,applicationName\ninvalid,abc,0,A,Foo".write(to: invalid, atomically: true, encoding: .utf8)
        do {
            _ = try service.importRecords(from: invalid, mode: .replace, database: database)
            preconditionFailure("Invalid import committed")
        } catch is DataTransferError {}
        let broken = temp.appendingPathComponent("broken.json")
        let invalidDate = KeyPressRecord(timestamp: Date(timeIntervalSince1970: 1e40), keyCode: 1,
                                         key: "S", applicationName: "Notes", bundleIdentifier: nil)
        try JSONEncoder().encode([all[0], invalidDate]).write(to: broken)
        do {
            _ = try service.importRecords(from: broken, mode: .replace, database: database)
            preconditionFailure("Invalid timestamp committed")
        } catch is DataTransferError {}
        let afterFailedImport = try database.records(query: .all, after: nil, limit: 10)
        precondition(afterFailedImport == all)
        let query = DataEditorQuery(fromDate: nil, toDate: nil, applicationName: "Notes", searchText: "",
                                    issueFilter: .all, referenceDate: next)
        let page = try store.dataEditorPage(query: query, limit: 1, offset: 0)
        precondition(page.totalCount == 2 && page.records.count == 1)
        let deleted = try store.deleteRecords(ids: [page.records[0].id])
        precondition(deleted == 1 && store.recordCount == 3 && store.mouseClickRecordCount == 2)
        let removed = try store.deleteKeyPressRecords(from: start, to: next)
        precondition(removed == 3 && store.mouseClickRecordCount == 2)
        store.clearAllRecords()
        precondition(!store.hasExportableData)
        print("PASS  keyboard privacy / app summaries / playback / read-only migration / JSON CSV XLSX / rollback / editing")
        try localImportChecks()
        try keyboardHistoryChecks()
    }

    static func keyboardHistoryChecks() throws {
        func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
            cal.date(from: DateComponents(year: year, month: month, day: day))!
        }
        let first = date(2026, 8, 26), native = date(2026, 12, 30), end = date(2027, 1, 2)
        let all = DateInterval(start: date(1970, 1, 1), end: end)
        let history = try KeyDiaryDatabase(databaseURL: temp.appendingPathComponent("history/key-diary.sqlite"))
        let diary = try DiaryStore(folder: temp.appendingPathComponent("history/diary"))
        var local = Frame(machine: "local", date: native.addingTimeInterval(90))
        local.stats[.keys] = 3
        local.stats[.shortcuts] = 1
        local.stats[.left] = 1
        local.keys = ["0": 2, "1": 1]
        local.keyboardByApp = ["Notes": KeyboardSummary(keys: ["0": 2], left: 1, shortcuts: 1)]
        var remote = local
        remote.machine = "other"
        remote.id = UUID().uuidString
        try diary.save([local, remote])
        func report(_ source: KeyboardStatisticsSource, machine: String? = "local",
                    range: DateInterval? = nil) throws -> Report {
            try diary.keyboardReport(range ?? all, machine: machine, local: "local", source: source, history: history)
        }
        let before = try report(.combined)
        precondition(before.rows.first?.date == native && before.total.stats.n(.keys) == 3)
        func key(_ date: Date, code: UInt16 = 0, app: String = "Notes") -> KeyPressRecord {
            KeyPressRecord(timestamp: date, keyCode: code, key: "Test", applicationName: app, bundleIdentifier: nil)
        }
        // One replay key overlaps the diary, another has no diary classification.
        // Keep a different app and a different hour even when the code matches.
        let early = key(first.addingTimeInterval(300))
        try history.insertInputs(keyPresses: [
            early, key(native), key(native, code: 1), key(native, app: "Mail"),
            key(native.addingTimeInterval(3600)), key(end.addingTimeInterval(-0.001), code: 4), key(end)
        ], mouseClicks: [
            MouseClickRecord(timestamp: date(2026, 9, 3), button: .right, applicationName: "Mail", bundleIdentifier: nil),
            MouseClickRecord(timestamp: native, button: .left, applicationName: "Notes", bundleIdentifier: nil)
        ])
        let combined = try report(.combined)
        precondition(combined.rows.first?.date == first && combined.days.count == 4)
        precondition(combined.total.keys == ["0": 5, "1": 1, "4": 1] && combined.total.stats.n(.keys) == 7)
        precondition(combined.total.keyboardSummary(for: ["Mail"]) == KeyboardSummary(keys: ["0": 1], right: 1))
        precondition(combined.total.stats.n(.shortcuts) == 1 && combined.total.stats.n(.left) == 1)
        let replay = try report(.history)
        precondition(replay.total.stats.n(.keys) == 6 && replay.total.stats[.shortcuts] == nil)
        let other = try report(.combined, machine: "other")
        let both = try report(.combined, machine: nil)
        precondition(other.total.stats.n(.keys) == 3 && both.total.stats.n(.keys) == 10)
        let earlyDay = try report(.combined, range: DateInterval(start: first, duration: 86400))
        precondition(earlyDay.total.keys == ["0": 1] && earlyDay.days.count == 1)
        let nativeOnly = try report(.diary)
        precondition(nativeOnly.total.keys == before.total.keys && nativeOnly.rows.first?.date == native)
        try history.delete(ids: [early.id])
        let edited = try report(.combined)
        precondition(edited.rows.first?.date == date(2026, 9, 3) && edited.total.stats.n(.keys) == 6)
        try history.deleteAll()
        let cleared = try report(.combined)
        precondition(cleared.total.keys == before.total.keys && cleared.rows.first?.date == native)
        print("PASS  keyboard 2026-08-26 to 2027-01-01 / combined, diary, replay / overlap / machines / edits")
    }

    static var keyDiaryLocations: [KeyDiarySource.Location] {
        KeyDiarySource.locations(home: temp.appendingPathComponent("migration-home"))
    }

    @MainActor static func localImportChecks() throws {
        let folders = keyDiaryLocations
        let container = temp.appendingPathComponent("migration-home/Library/Containers/com.MrSouthWall.KeyDiary/Data/Library/Application Support/KeyDiary")
        let old = temp.appendingPathComponent("migration-home/Library/Application Support/KeyDiary")
        guard case .missing = folders[0].inspect() else { preconditionFailure("Unexpected local data") }
        let sandbox = try KeyDiaryDatabase(databaseURL: container.appendingPathComponent("key-diary.sqlite"))
        let legacy = try KeyDiaryDatabase(databaseURL: old.appendingPathComponent("key-diary.sqlite"))
        let day = cal.startOfDay(for: now).addingTimeInterval(-86400 * 10)
        let keys = (0..<12_345).map { i in
            KeyPressRecord(timestamp: day.addingTimeInterval(Double(i) * 0.2), keyCode: 0, key: "A",
                           applicationName: i % 2 == 0 ? "Notes" : "Mail", bundleIdentifier: nil)
        }
        let clicks = (0..<725).map { i in
            MouseClickRecord(timestamp: day.addingTimeInterval(Double(i)), button: .left,
                             applicationName: "Notes", bundleIdentifier: nil)
        }
        // The 510 already imported from the old location overlap with 500 sandbox keys.
        try legacy.insertInputs(keyPresses: Array(keys.prefix(510)), mouseClicks: [])
        try sandbox.insertInputs(keyPresses: Array(keys.dropFirst(10)), mouseClicks: clicks)
        guard case let .ready(app, a) = folders[0].inspect(), case let .ready(other, b) = folders[1].inspect() else {
            preconditionFailure("Both Key Diary databases must be found, including committed WAL records")
        }
        precondition(a.keys == 12_335 && a.clicks == 725 && b.keys == 510 && b.clicks == 0)
        let legacyRow = KeyDiaryImportView.Row(location: folders[1], status: .ready(other, b), selected: true)
        var blocked = KeyDiaryImportView.Row(location: folders[0], status: .unavailable("Access denied"), selected: true)
        precondition(KeyDiaryImportView.selectedSources(in: [blocked, legacyRow]).isEmpty)
        blocked.selected = false
        precondition(KeyDiaryImportView.selectedSources(in: [blocked, legacyRow]).count == 1)
        precondition(KeyDiaryImportView.selectedSources(in: [legacyRow, legacyRow]).count == 1)
        let bad = temp.appendingPathComponent("bad-key-diary")
        try fm.createDirectory(at: bad, withIntermediateDirectories: true)
        try Data("broken".utf8).write(to: bad.appendingPathComponent("key-diary.sqlite"))
        try JSONEncoder().encode([keys[0]]).write(to: bad.appendingPathComponent("key-presses.json"))
        guard case .unavailable = KeyDiarySource.Location(title: "Test", folder: bad).inspect() else {
            preconditionFailure("Unreadable database was silently replaced by stale JSON")
        }
        let target = try KeyDiaryDatabase(inMemory: true)
        let service = DataTransferService()
        let initial = try service.importRecords(from: [other], mode: .merge, database: target)
        precondition(initial.inserted == 510)
        do {
            let absent = KeyDiarySource(file: temp.appendingPathComponent("missing.sqlite"))
            _ = try service.importRecords(from: [app, absent], mode: .merge, database: target)
            preconditionFailure("Partial local import committed")
        } catch is KeyDiaryDatabaseError {}
        let keysBefore = try target.count(), clicksBefore = try target.mouseClickCount()
        precondition(keysBefore == 510 && clicksBefore == 0)
        let store = KeyDiaryStore(database: target)
        defer { store.prepareForTermination() }
        store.toggleApplicationSelection("Mail")
        store.importData(from: [app, other], mode: .merge)
        store.selectRange(Period.all.interval())
        let deadline = Date().addingTimeInterval(20)
        while store.isDataTransferInProgress && Date() < deadline { pump(0.05) }
        precondition(!store.isDataTransferInProgress && store.selectedApplications.isEmpty)
        precondition(store.recordCount == keys.count && store.filteredRecordCount == keys.count)
        precondition(store.filteredMouseClickCounts.total == clicks.count && store.playbackRecordCount == keys.count)
        let history = try target.statistics(in: Period.all.interval(), calendar: cal, cancelled: { false })
        precondition(history.first?.date == day && Frame.total(history).keys == ["0": keys.count])
        precondition(Frame.total(history).keyboardSummary(for: ["Notes"]).left == clicks.count)
        let repeatImport = try service.importRecords(from: [app, other], mode: .merge, database: target)
        precondition(repeatImport.inserted == 0 && repeatImport.duplicates == 13_570)
        let query = DataEditorQuery(fromDate: nil, toDate: nil, applicationName: nil, searchText: "",
                                    issueFilter: .all, referenceDate: now)
        let page = try target.editorPage(query: query, limit: 250, offset: 12_250)
        precondition(page.totalCount == keys.count && page.records.count == 95)
        let sourceKeys = try sandbox.count(), legacyKeys = try legacy.count()
        precondition(sourceKeys == a.keys && legacyKeys == b.keys)
        print("PASS  dual Key Diary sources / live WAL / 510 to 12,345 keys + 725 clicks / final page / filters / rollback")
    }

    @MainActor static func keyboardMedia() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        var result: Result<Void, Error>?
        let job = Task { @MainActor in
            do {
                let resources = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("MacDiary/Keyboard")
                let samples = try fm.contentsOfDirectory(at: resources.appendingPathComponent("Sounds"),
                                                        includingPropertiesForKeys: nil).filter { $0.pathExtension == "mp3" }
                precondition(samples.count == 151)
                for file in samples {
                    let sound = try AVAudioFile(forReading: file)
                    precondition(sound.length > 0)
                }
                let demo = resources.appendingPathComponent("Aurora.mp4")
                let movies = [KeyPressRecord(timestamp: now, keyCode: 0, key: "A", applicationName: "Notes", bundleIdentifier: nil),
                              KeyPressRecord(timestamp: now.addingTimeInterval(0.3), keyCode: 49, key: "Space",
                                             applicationName: "Notes", bundleIdentifier: nil)]
                for codec in PlaybackVideoCodec.allCases {
                    let settings = PlaybackVideoSettings(container: codec == .h264 ? .mp4 : .mov, codec: codec,
                                                         resolution: .hd720, frameRate: .fps24)
                    let url = temp.appendingPathComponent("test-\(codec).\(settings.filenameExtension)")
                    let audio = KeySoundConfiguration(isEnabled: codec == .h264, style: .pianoKeyboard, volume: 0.4)
                    try await PlaybackVideoExporter().export(records: movies, speed: 3, dateRangeTitle: "今天",
                        applicationTitle: "Notes", settings: settings, keySoundConfiguration: audio, to: url)
                    let asset = AVURLAsset(url: url)
                    let videos = try await asset.loadTracks(withMediaType: .video)
                    let tracks = try await asset.loadTracks(withMediaType: .audio)
                    let size = try await videos.first?.load(.naturalSize)
                    precondition(size == CGSize(width: 1280, height: 720) && !tracks.isEmpty == audio.isEnabled)
                    if #available(macOS 13, *) {
                        let generator = AVAssetImageGenerator(asset: asset)
                        generator.requestedTimeToleranceBefore = .zero
                        let frame = try await generator.image(at: CMTime(seconds: 0.05, preferredTimescale: 24)).image
                        if let idx = CommandLine.arguments.firstIndex(of: "--keyboard-frames") {
                            let folder = URL(fileURLWithPath: CommandLine.arguments[idx + 1])
                            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                            try NSBitmapImageRep(cgImage: frame).representation(using: .png, properties: [:])?
                                .write(to: folder.appendingPathComponent("export-\(codec).png"))
                        }
                    }
                    print("PASS  keyboard movie \(codec)")
                }
                let source = KeyboardCinemaExportSource(url: demo, title: "极光", colorMode: .binary,
                                                        framingMode: .fit, isInverted: true)
                let url = temp.appendingPathComponent("pixel.mp4")
                try await KeyboardCinemaVideoExporter(maximumDuration: 0.12).export(source: source, to: url)
                let tracks = try await AVURLAsset(url: url).loadTracks(withMediaType: .video)
                precondition(tracks.count == 1)
                let previous = try Data(contentsOf: url)
                let cancel = Task { @MainActor in
                    try await KeyboardCinemaVideoExporter().export(source: source, to: url)
                }
                cancel.cancel()
                do {
                    try await cancel.value
                    preconditionFailure("Cancelled movie committed")
                } catch is CancellationError {}
                let kept = try Data(contentsOf: url)
                precondition(kept == previous)
                print("PASS  keyboard cinema export / keep existing movie on cancel / bundled audio sample decoding")
                result = .success(())
            } catch { result = .failure(error) }
        }
        let deadline = Date().addingTimeInterval(100)
        while result == nil && Date() < deadline { pump(0.05) }
        guard let result else { job.cancel(); throw DiaryError("键盘媒体测试超时") }
        try result.get()
    }
}

extension Checks {
    // Opt-in scale test. Generate anonymous records in bounded batches in a
    // temporary WAL database, never using the installed app's history.
    @MainActor static func keyboardLoad() throws {
        let url = temp.appendingPathComponent("load/key-diary.sqlite")
        let database = try KeyDiaryDatabase(databaseURL: url)
        let diary = try DiaryStore(folder: temp.appendingPathComponent("load/diary"))
        let start = cal.date(from: DateComponents(year: 2026, month: 8, day: 26))!
        let end = cal.date(from: DateComponents(year: 2027, month: 1, day: 2))!
        let all = DateInterval(start: Date(timeIntervalSince1970: 0), end: end)
        for i in 0..<200 {
            let keys = (0..<13_000).map { j in
                let index = i * 13_000 + j
                return KeyPressRecord(timestamp: start.addingTimeInterval(Double(index * 4)),
                                      keyCode: UInt16(index % 96), key: "Key",
                                      applicationName: "App \(index / 500 % 35)", bundleIdentifier: nil)
            }
            let clicks = (0..<8_000).map { j in
                let index = i * 8_000 + j
                return MouseClickRecord(timestamp: start.addingTimeInterval(Double(index * 6)),
                                        button: index % 5 == 0 ? .right : .left,
                                        applicationName: "App \(index / 500 % 35)", bundleIdentifier: nil)
            }
            try database.insertInputs(keyPresses: keys, mouseClicks: clicks)
        }
        let ready = Date()
        let store = KeyDiaryStore(database: database, now: end)
        defer { store.prepareForTermination() }
        let opened = Date()
        precondition(store.loadingHistoryInfo && store.earliestRecord == start)
        let infoDeadline = opened.addingTimeInterval(30)
        while store.loadingHistoryInfo && Date() < infoDeadline { pump(0.01) }
        precondition(store.applications.count == 36 && store.recordCount == 2_600_000)
        let loaded = Date()
        func combined() throws -> Report {
            try diary.keyboardReport(all, machine: "local", local: "local", source: .combined, history: database)
        }
        let report = try combined()
        let first = Date()
        precondition(report.rows.first?.date == start && report.total.stats.n(.keys) == 2_600_000)
        precondition(report.total.stats.n(.left) == 1_280_000 && report.total.stats.n(.right) == 320_000)
        let again = try combined()
        precondition(again.total.keyboardByApp == report.total.keyboardByApp)
        let cached = Date()
        store.selectRange(all)
        precondition(store.loadingPlayback)
        store.selectRange(DateInterval(start: end, duration: 86400))
        store.selectRange(all)
        let queued = Date()
        let deadline = queued.addingTimeInterval(90)
        var ticks = 0
        while store.loadingPlayback && Date() < deadline { pump(0.025); ticks += 1 }
        precondition(!store.loadingPlayback && store.playbackRecordCount == 2_600_000 && ticks > 0)
        precondition(store.filteredMouseClickCounts.total == 1_600_000 && store.filteredKeyCounts.count == 96)
        print("PASS  4.2M keyboard records / \(report.rows.count) hours / \(ticks) responsive main loop ticks")
        print(String(format: "open %.3fs, info %.3fs, cold %.3fs, cached %.3fs, enqueue %.3fs, playback %.3fs",
                     opened.timeIntervalSince(ready), loaded.timeIntervalSince(opened), first.timeIntervalSince(loaded), cached.timeIntervalSince(first),
                     queued.timeIntervalSince(cached), Date().timeIntervalSince(queued)))
    }
}
