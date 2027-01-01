import Foundation

/// A user-selected folder grants access to the SQLite file and its live WAL together.
nonisolated struct KeyDiarySource: Sendable {
    let file: URL
    private let accessURL: URL

    init(file: URL, folder: URL? = nil) {
        self.file = file
        accessURL = folder ?? file
    }

    func withAccess<T>(_ body: (URL) throws -> T) rethrows -> T {
        let scoped = accessURL.startAccessingSecurityScopedResource()
        defer { if scoped { accessURL.stopAccessingSecurityScopedResource() } }
        return try body(file)
    }

    struct Counts: Equatable, Sendable {
        var keys = 0
        var clicks = 0
        var total: Int { keys + clicks }
    }

    enum Status: Sendable {
        case checking
        case missing
        case unavailable(String)
        case ready(KeyDiarySource, Counts)
    }

    struct Location: Sendable {
        let title: String
        let folder: URL

        func inspect() -> Status {
            let scoped = folder.startAccessingSecurityScopedResource()
            defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
            do {
                // Never substitute a stale JSON file if the SQLite database is protected.
                for name in ["key-diary.sqlite", "key-presses.json"] {
                    let url = folder.appendingPathComponent(name)
                    do {
                        _ = try FileManager.default.attributesOfItem(atPath: url.path)
                    } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                        continue
                    }
                    let source = KeyDiarySource(file: url, folder: folder)
                    if url.pathExtension == "json" {
                        return .ready(source, try DataTransferService().jsonCounts(at: url))
                    }
                    let db = try KeyDiaryDatabase(reading: url)
                    let counts = try Counts(keys: db.count(), clicks: db.hasMouseRecordsTable() ? db.mouseClickCount() : 0)
                    return .ready(source, counts)
                }
                return .missing
            } catch {
                return .unavailable(error.localizedDescription)
            }
        }
    }

    static func locations(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [Location] {
        let library = home.appendingPathComponent("Library", isDirectory: true)
        let container = library.appendingPathComponent("Containers/com.MrSouthWall.KeyDiary/Data/Library", isDirectory: true)
        let folder = "Application Support/KeyDiary"
        return [
            Location(title: "Key Diary · 应用沙盒", folder: container.appendingPathComponent(folder, isDirectory: true)),
            Location(title: "Key Diary · 普通目录", folder: library.appendingPathComponent(folder, isDirectory: true)),
        ]
    }
}
