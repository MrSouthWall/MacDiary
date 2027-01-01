import Foundation

/// Keep the previous export until the encoder, audio muxer or data writer has finished.
final class KeyboardExportFile {
    private let destination: URL
    private let directory: URL
    let url: URL

    init(_ destination: URL) throws {
        self.destination = destination
        directory = destination.deletingLastPathComponent()
            .appendingPathComponent(".MacDiary-\(UUID().uuidString)", isDirectory: true)
        url = directory.appendingPathComponent(destination.lastPathComponent)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
    }

    func commit() throws {
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: url)
        } else {
            try fm.moveItem(at: url, to: destination)
        }
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}
