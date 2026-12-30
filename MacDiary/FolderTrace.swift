import AppKit
import CoreServices

// This session has no reference to the recorder or database. Paths are held
// only while the user is inspecting the selected directory.
final class FolderTrace {
    let root: String
    private var timer: Timer?
    private var stream: FSEventStreamRef?
    private var deadline = Date()
    private var pending = false
    private var offsets = [String: Int64]()
    private var rows = [DiaryTable.Row]()
    private var active = false
    private var names = [String: String]()
    private var update: (([DiaryTable.Row], Int) -> Void)?
    init(_ url: URL) {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        root = path.hasSuffix("/") ? path : path + "/"
    }
    func start(update: @escaping ([DiaryTable.Row], Int) -> Void) {
        self.update = update
        active = true
        deadline = Date().addingTimeInterval(60)
        var ctx = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil
        )
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        stream = FSEventStreamCreate(
            nil,
            { _, context, count, paths, flags, _ in
                guard let context else { return }
                let trace = Unmanaged<FolderTrace>.fromOpaque(context).takeUnretainedValue()
                let pointers = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
                for i in 0..<min(count, 200) {
                    let path = String(cString: pointers[i])
                    guard path.hasPrefix(trace.root) else { continue }
                    trace.modified(String(path.dropFirst(trace.root.count)), flags[i])
                }
            }, &ctx, [root] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.6, flags)
        if let stream {
            FSEventStreamSetDispatchQueue(stream, .main)
            FSEventStreamStart(stream)
        }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.tick() }
        tick()
    }
    private func modified(_ name: String, _ flags: FSEventStreamEventFlags) {
        let actions = [
            (kFSEventStreamEventFlagItemRemoved, "移除"), (kFSEventStreamEventFlagItemRenamed, "重命名"),
            (kFSEventStreamEventFlagItemModified, "修改"), (kFSEventStreamEventFlagItemCreated, "创建"),
        ]
        guard let label = actions.first(where: { flags & UInt32($0.0) != 0 })?.1 else { return }
        add(name, names[name] ?? "未匹配", label)
    }
    private func add(_ file: String, _ process: String, _ text: String) {
        rows.insert(DiaryTable.Row(file, [file, process, text, Fmt.date(Date(), "HH:mm:ss")]), at: 0)
        if rows.count > 150 { rows.removeLast() }
    }
    private func tick() {
        guard active else { return }
        if Date() >= deadline {
            stop()
            return
        }
        guard !pending else { return }
        pending = true
        let path = root
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var buffer = [MDOpenFile](repeating: MDOpenFile(), count: 512)
            let count = Int(MDFilesInFolder(path, &buffer, 512))
            var observed = [(String, Int32, Int32, Int32, Int64)]()
            for var file in buffer.prefix(count) {
                let name = withUnsafeBytes(of: &file.relative) {
                    String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
                }
                observed.append((name, file.pid, file.fd, file.mode, file.offset))
            }
            let snapshot = observed
            DispatchQueue.main.async { [weak self] in
                guard let self, self.active else { return }
                self.pending = false
                self.names.removeAll()
                var offsets = [String: Int64]()
                for (name, pid, fd, mode, offset) in snapshot {
                    let process = NSRunningApplication(processIdentifier: pid)?.localizedName ?? "PID \(pid)"
                    let key = "\(pid)/\(fd)/\(name)"
                    self.names[name] = process
                    offsets[key] = offset
                    guard self.offsets[key] != offset else { continue }
                    let access = mode == 1 ? "只读" : mode == 2 ? "只写" : "读写"
                    self.add(name, process, access + (self.offsets[key] == nil ? "打开" : "偏移变化"))
                }
                self.offsets = offsets
                self.update?(self.rows, Int(ceil(self.deadline.timeIntervalSinceNow)))
            }
        }
    }
    func stop() {
        active = false
        timer?.invalidate()
        timer = nil
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
        update?(rows, 0)
        update = nil
        names.removeAll()
        rows.removeAll()
        offsets.removeAll()
    }
    deinit { stop() }
}

extension Dashboard {
    func endTrace() {
        guard let trace else { return }
        trace.stop()
        self.trace = nil
        if section == .apps { render() }
    }
    func folderPanel() {
        let list = UI.column([])
        let status = UI.label("60 秒 · 路径不保存", .secondary)
        let stop = ActionButton("停止并清空") { [weak self] in self?.endTrace() }
        stop.isHidden = true
        list.isHidden = true
        let choose = ActionButton("选择文件夹…", icon: "folder") { [weak self, weak list, weak status, weak stop] in
            guard let self, let list, let status else { return }
            self.pickFolder { [weak self, weak list, weak status, weak stop] url in
                guard let self, let list, let status else { return }
                self.trace?.stop()
                stop?.isHidden = false
                list.isHidden = false
                let trace = FolderTrace(url)
                self.trace = trace
                trace.start { [weak list, weak status] rows, remaining in
                    guard let list else { return }
                    status?.stringValue = remaining > 0 ? "剩余 \(remaining) 秒" : "已停止"
                    for view in list.arrangedSubviews { view.removeFromSuperview() }
                    let table = DiaryTable(["相对路径", "可能相关的进程", "操作", "时间"], rows: rows, height: 235)
                    UI.append(table, to: list)
                }
            }
        }
        choose.isEnabled = !recorder.paused
        add(
            UI.card([
                UI.title("实时追踪", symbol: "folder",
                    help: "仅观察选定目录 60 秒，路径不写入日记。进程按同时打开的文件匹配，不能据此确定实际读写量。",
                    trailing: UI.row([status, stop, choose], gap: UI.Space.row)),
                list,
            ]))
    }
}
