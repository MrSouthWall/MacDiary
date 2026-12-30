import AppKit
import UniformTypeIdentifiers

enum Writer {
    static func csv(_ rows: [Frame], header: Bool = true, formatter: ISO8601DateFormatter = ISO8601DateFormatter())
        -> String
    {
        let keys = Metric.allCases
        func escaped(_ text: String) -> String {
            var value = text
            if let initial = value.first, "=+-@\t\r\n".contains(initial) { value = "'" + value }
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        let fmt = formatter
        if !fmt.formatOptions.contains(.withFractionalSeconds) { fmt.formatOptions.insert(.withFractionalSeconds) }
        var output =
            header
            ? "\u{FEFF}"
                + (["time", "machine", "origin", "type", "name", "detail"] + keys.map(\.rawValue)).joined(
                    separator: ",") + "\r\n" : ""
        for row in rows {
            let prefix = [fmt.string(from: row.date), row.machine, row.origin.rawValue]
            func write(_ kind: String, _ name: String, _ detail: String, _ values: Values) {
                output += (prefix + [kind, name, detail]).map(escaped).joined(separator: ",") + ","
                output += keys.map { values[$0].map { String($0) } ?? "" }.joined(separator: ",") + "\r\n"
            }
            if let event = row.event {
                write(event.warning ? "warning" : "event", event.title, event.detail, Values())
                continue
            }
            if !row.stats.fields.isEmpty { write("machine", "", "", row.stats) }
            for item in row.drives.values {
                write("drive", item.name, item.id, item.stats)
                if let status = item.smart {
                    let last = status.succeeded.map { fmt.string(from: $0) } ?? ""
                    write("smart", item.id, [fmt.string(from: status.checked), last, status.failure ?? "ok"].joined(separator: " | "), Values())
                }
            }
            if let extra = row.telemetry {
                for (name, stats) in extra.interfaces { write("interface", name, "", stats) }
                let sampled = extra.thermalAt.map { fmt.string(from: $0) } ?? ""
                for (key, reading) in extra.sensors ?? [:] {
                    var stats = Values()
                    stats[key.hasPrefix("F") ? .fan : (key.lowercased().hasPrefix("tg") ? .gpuTemperature : .temperature)] = reading
                    write("sensor", key, sampled, stats)
                }
                if let date = extra.trafficAt {
                    write("probe", "nettop", fmt.string(from: date) + (extra.trafficFailed == true ? " failed" : " ok"), Values())
                }
            }
            for app in row.apps.values { write("process", app.name, app.process, app.stats) }
            for (key, count) in row.keys {
                var v = Values()
                v[.keys] = Double(count)
                write("key", key, "", v)
            }
        }
        return output
    }
    static func export(store: DiaryStore, range: DateInterval, machine: String?, format: Int, to url: URL) throws {
        let files = FileManager.default
        let temporary = url.deletingLastPathComponent().appendingPathComponent("." + UUID().uuidString + ".part")
        guard files.createFile(atPath: temporary.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw DiaryError("无法创建导出文件。")
        }
        defer { try? files.removeItem(at: temporary) }
        let handle = try FileHandle(forWritingTo: temporary)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let formatter = ISO8601DateFormatter()
        var first = true
        var drives = [String: Frame]()
        var firstMeasurement: Date?
        func write(_ text: String) throws { try handle.write(contentsOf: Data(text.utf8)) }
        if format == 0 { try write(csv([])) }
        if format == 1 {
            try write(#"{"format":1,"computers":"#)
            let devices = try store.computers().filter { machine == nil || $0.key == machine }
            try handle.write(contentsOf: encoder.encode(devices))
            try write(#","records":["#)
        }
        try store.visit(range, machine: machine) { row in
            switch format {
            case 0: try write(csv([row], header: false, formatter: formatter))
            case 1:
                if !first { try write(",") }
                var exported = row
                if row.event != nil {
                    let seconds = row.date.timeIntervalSince1970
                    exported.event?.archiveSubsecond = seconds - floor(seconds)
                    exported.date = Date(timeIntervalSince1970: floor(seconds))
                }
                try handle.write(contentsOf: encoder.encode(exported))
            default:
                for (id, item) in row.drives {
                    if firstMeasurement == nil { firstMeasurement = row.date }
                    var summary = drives[id] ?? Frame(machine: row.machine, date: row.date)
                    summary.merge(Frame(machine: row.machine, date: row.date, drives: [id: item]))
                    summary.date = row.date
                    drives[id] = summary
                }
            }
            first = false
        }
        if format == 1 { try write("]}") }
        if format == 3 {
            guard !drives.isEmpty else { throw DiaryError("所选时间没有硬盘记录。") }
            let measuredRange = DateInterval(start: firstMeasurement ?? range.start, end: range.end)
            try write(health(drives.values.sorted { $0.date < $1.date }, range: measuredRange))
        }
        try handle.close()
        if files.fileExists(atPath: url.path) {
            _ = try files.replaceItemAt(url, withItemAt: temporary)
        } else {
            try files.moveItem(at: temporary, to: url)
        }
    }
    static func health(_ rows: [Frame], range: DateInterval) -> String {
        let date = Fmt.date(range.end.addingTimeInterval(-1), "yyyy-MM-dd")
        let first = Fmt.date(range.start, "yyyy-MM-dd")
        var lines = ["MacDiary · 硬盘健康报告", first + " 至 " + date, "控制器累计值与所选区间读写量分别列出。寿命为磨损估算，无法预测故障时间。"]
        for drive in Frame.total(rows).drives.values.sorted(by: { $0.name < $1.name }) {
            lines += ["", drive.name, drive.link + " · " + drive.bsd + " · 固件 " + drive.firmware]
            if let last = rows.last(where: { $0.drives[drive.id] != nil }) {
                lines.append("最近采样    " + Fmt.date(last.date, "yyyy-MM-dd HH:mm:ss"))
            }
            if let status = drive.smart {
                lines.append("SMART    " + status.summary)
                if status.failure != nil { lines.append("健康指标仅显示区间内最后一次成功读数。") }
            }
            for key in [
                Metric.capacity, .health, .temperature, .warning, .lifeRead, .lifeWrite, .hours, .cycles, .unsafe,
                .spare, .spareLimit, .mediaErrors, .errorLog, .hotMinutes, .warmMinutes, .read, .write, .errors,
                .retries, .latency, .readOps, .writeOps, .readSize, .writeSize, .iops, .readTime, .writeTime, .readDelay, .writeDelay,
                .readErrors, .writeErrors, .readRetries, .writeRetries, .wear, .hostReads, .hostWrites, .busyMinutes,
            ] {
                lines.append((key == .cycles ? "通电次数" : key.title) + "    " + drive.stats.text(key))
            }
        }
        return lines.joined(separator: "\n")
    }
    @MainActor static func png(_ view: NSView) throws -> Data {
        view.layoutSubtreeIfNeeded()
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0, bounds.width * bounds.height < 16e6,
            let image = view.bitmapImageRepForCachingDisplay(in: bounds)
        else { throw DiaryError("页面尺寸过大，请缩小范围后再导出。") }
        func prepareTables(_ root: NSView) {
            if let list = root as? DiaryTable {
                list.prepareForSnapshot()
            } else {
                root.subviews.forEach(prepareTables)
            }
        }
        if view is FlippedView { prepareTables(view) }
        view.cacheDisplay(in: bounds, to: image)
        guard let data = image.representation(using: .png, properties: [:]) else { throw DiaryError("无法生成图表。") }
        return data
    }
}

extension Dashboard {
    func message(_ title: String, _ info: String) {
        guard let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = info
        alert.addButton(withTitle: "好")
        alert.beginSheetModal(for: window)
    }
    func done(_ result: Result<String, Error>) {
        switch result {
        case .success(let text): message("操作完成", text)
        case .failure(let error): message("无法完成操作", error.localizedDescription)
        }
        reload()
    }
    func pickFolder(_ action: @escaping (URL) -> Void) {
        guard let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: window) { result in
            if result == .OK, let url = panel.url { action(url) }
        }
    }
    func export(index: Int) {
        guard let window = view.window else { return }
        if index == 2 && (trace != nil || section == .settings) {
            message("当前页面包含隐私信息", "请先关闭文件活动或切换到统计页面再保存。")
            return
        }
        let panel = NSSavePanel()
        let types: [UTType] = [.commaSeparatedText, .json, .png, .plainText]
        panel.allowedContentTypes = [types[index]]
        panel.nameFieldStringValue =
            "MacDiary-" + Fmt.date(Date(), "yyyyMMdd-HHmm") + "." + ["csv", "json", "png", "txt"][index]
        let range = range
        let machine = machine
        panel.beginSheetModal(for: window) { [weak self] result in
            guard result == .OK, let url = panel.url, let self else { return }
            if index == 2 {
                do { try Writer.png(self.page).write(to: url, options: .atomic) } catch {
                    self.message("保存失败", error.localizedDescription)
                }
                return
            }
            self.recorder.read(purpose: .export,
                { store -> Void in
                    try Writer.export(store: store, range: range, machine: machine, format: index, to: url)
                },
                then: { result in
                    if case .failure(let error) = result { self.message("导出失败", error.localizedDescription) }
                })
        }
    }
    func importArchive() {
        guard let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.message = "选择另一台 Mac 导出的 MacDiary JSON 归档。已有记录会自动跳过。"
        panel.beginSheetModal(for: window) { [weak self] result in
            guard let self, result == .OK, let url = panel.url else { return }
            self.recorder.work(
                { store -> String in
                    let decoder = JSONDecoder()
                    decoder.dateDecodingStrategy = .iso8601
                    let archive = try decoder.decode(Archive.self, from: Data(contentsOf: url, options: .mappedIfSafe))
                    let count = try store.merge(archive, excluding: self.recorder.machine)
                    return "新增 \(count) 条记录，可在主页面切换设备。"
                }, then: self.done)
        }
    }
}
