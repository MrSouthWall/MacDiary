import Foundation

/// Only read specific XML members. Paths from a workbook never become filesystem paths.
enum WorkbookArchive {
    private static func run(_ executable: String, _ arguments: [String], in directory: URL? = nil,
                            output: FileHandle? = nil) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/" + executable)
        task.arguments = arguments
        task.currentDirectoryURL = directory
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = output ?? FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try task.run()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw DataTransferError.unableToCreateWorkbook }
    }

    static func write(_ paths: [String], in folder: URL, to url: URL) throws {
        try run("zip", ["-q", url.path, "--"] + paths, in: folder)
    }

    static func read(_ url: URL, into folder: URL) throws -> [String] {
        let manifest = folder.appendingPathComponent("entries")
        try readMember(["-Z1", url.path], to: manifest)
        let entries = try String(contentsOf: manifest, encoding: .utf8).split(whereSeparator: \.isNewline)
        return entries.map(String.init).filter {
            $0 == "xl/sharedStrings.xml" ||
                $0.range(of: #"^xl/worksheets/[A-Za-z0-9_ -]+[.]xml$"#, options: .regularExpression) != nil
        }
    }

    static func extract(_ name: String, from url: URL, to target: URL) throws {
        try readMember(["-p", url.path, name], to: target)
    }

    private static func readMember(_ arguments: [String], to url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil,
                                             attributes: [.posixPermissions: 0o600]) else {
            throw DataTransferError.unableToCreateFile
        }
        let output = try FileHandle(forWritingTo: url)
        defer { try? output.close() }
        try run("unzip", arguments, output: output)
    }
}
