import AppKit
import SwiftUI

struct KeyDiaryImportView: View {
    struct Row {
        var location: KeyDiarySource.Location
        var status: KeyDiarySource.Status = .checking
        var selected = false
        var detail: String {
            switch status {
            case .checking: return "正在核对记录…"
            case .missing: return "未找到 Key Diary 数据库"
            case .unavailable: return "无法读取，请重新选择 KeyDiary 文件夹"
            case .ready(_, let counts): return "\(counts.keys.formatted()) 次按键 · \(counts.clicks.formatted()) 次点击"
            }
        }

        var canSelect: Bool {
            switch status {
            case .ready(_, let counts): return counts.total > 0
            case .unavailable: return true
            case .missing, .checking: return false
            }
        }

        var checking: Bool {
            if case .checking = status { return true }
            return false
        }

        var blocked: Bool {
            if case .unavailable = status { return true }
            return false
        }

        var help: String {
            if case .unavailable(let error) = status { return location.folder.path + "\n" + error }
            return location.folder.path
        }
    }

    @State private var rows: [Row]
    let finish: ([KeyDiarySource]) -> Void

    init(locations: [KeyDiarySource.Location] = KeyDiarySource.locations(), finish: @escaping ([KeyDiarySource]) -> Void) {
        _rows = State(initialValue: locations.map { Row(location: $0) })
        self.finish = finish
    }

    static func selectedSources(in rows: [Row]) -> [KeyDiarySource] {
        guard !rows.contains(where: { $0.checking || ($0.blocked && $0.selected) }) else { return [] }
        var paths = Set<String>()
        return rows.compactMap { row in
            guard row.selected, case .ready(let source, _) = row.status,
                  paths.insert(source.file.standardizedFileURL.path).inserted else { return nil }
            return source
        }
    }

    var body: some View {
        let chosen = Self.selectedSources(in: rows)
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Image(systemName: "keyboard").foregroundStyle(Color.accentColor)
                    Text("从这台 Mac 的 Key Diary 导入")
                }.font(.title3.bold())
                Text("勾选要合并的来源。相同 ID 只导入一次，原数据库会保留。")
                    .foregroundStyle(.secondary)
            }
            VStack(spacing: 0) {
                ForEach(rows.indices, id: \.self) { index in
                    if index > 0 { Divider().padding(.leading, 38) }
                    sourceRow(index)
                }
            }
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(nsColor: .separatorColor), lineWidth: 0.5))
            Text(rows.contains(where: \.blocked)
                 ? "点「选择文件夹」授权读取，或取消勾选该来源。如果系统仍限制访问，可从 Key Diary 导出 JSON，再用「合并导入」读取。"
                 : "导入后，打开「统计 → 回放记录」或「回放」即可查看全部时间、全部应用的记录。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("取消") { finish([]) }.keyboardShortcut(.cancelAction)
                Button("合并导入") { finish(chosen) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(chosen.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 478)
        .background(Color(nsColor: .windowBackgroundColor))
        .task {
            for index in rows.indices {
                if Task.isCancelled { return }
                await inspect(index)
            }
        }
    }

    private func sourceRow(_ index: Int) -> some View {
        let row = rows[index]
        return HStack(spacing: 10) {
            SwiftUI.Toggle(isOn: $rows[index].selected) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.location.title).fontWeight(.medium)
                    Text(row.detail).font(.caption).monospacedDigit()
                        .foregroundColor(row.blocked ? .orange : .secondary)
                }
            }
            .toggleStyle(.checkbox)
            .disabled(!row.canSelect)
            .help(row.help)
            Spacer()
            if row.checking {
                ProgressView().controlSize(.small)
            } else {
                Button(row.canSelect && !row.blocked ? "更改…" : "选择文件夹…") { chooseFolder(index) }
                    .controlSize(.small).help(row.location.folder.path)
            }
        }
        .padding(13)
    }

    @MainActor private func inspect(_ index: Int) async {
        let location = rows[index].location
        rows[index].status = .checking
        let status = await Task.detached(priority: .userInitiated) { location.inspect() }.value
        guard !Task.isCancelled else { return }
        rows[index].status = status
        // An inaccessible app container needs a grant or an explicit opt-out. Don't
        // silently report success after reading only the old, smaller database.
        rows[index].selected = rows[index].canSelect
    }

    private func chooseFolder(_ index: Int) {
        let panel = NSOpenPanel()
        panel.title = "选择 Key Diary 数据文件夹"
        panel.message = "请选择包含 key-diary.sqlite 的 KeyDiary 文件夹，以便同时读取最新记录。"
        panel.prompt = "选择文件夹"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = rows[index].location.folder
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        rows[index].location = .init(title: rows[index].location.title, folder: folder)
        Task { await inspect(index) }
    }
}
