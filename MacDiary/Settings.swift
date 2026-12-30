import AppKit
import ServiceManagement
import UserNotifications

extension Dashboard {
    func settings() {
        let prefs = recorder.preferences
        let times = [15.0, 30, 60, 300]
        let speed = Choice(["15 秒", "30 秒", "1 分钟", "5 分钟"], index: times.firstIndex(of: prefs.interval) ?? 2) {
            [weak self] i in
            self?.modify { $0.interval = times[i] }
        }
        let notifications = Toggle("异常时通知我", prefs.notifications) { [weak self] on in
            guard let self else { return }
            if !on {
                self.modify { $0.notifications = false }
                return
            }
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) {
                [weak self] allowed, error in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.modify { $0.notifications = allowed }
                    if !allowed {
                        self.message("通知未启用", error?.localizedDescription ?? "可在系统设置的通知面板中允许 MacDiary 发送通知。")
                    }
                }
            }
        }
        var top = [
            UI.title("后台记录", symbol: "waveform.path.ecg"),
            UI.row([UI.label("采样间隔"), speed, UI.space(), notifications]),
        ]
        if #available(macOS 13, *) {
            let login = Toggle("登录 Mac 时自动启动", SMAppService.mainApp.status == .enabled) { [weak self] on in
                do {
                    if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                    if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
                } catch { self?.message("无法调整登录启动", error.localizedDescription) }
                self?.render()
            }
            top.append(UI.row([login, UI.space()]))
        } else {
            top.append(UI.note("可在“系统偏好设置 → 用户与群组 → 登录项”中加入 MacDiary。"))
        }
        top.append(UI.note("关闭主窗口后继续在菜单栏记录。活跃时间按过去 60 秒内有操作估计。SMART 每 5 分钟读取一次。"))
        add(UI.card(top))

        var modules = [UI.title("统计模块", symbol: "switch.2")]
        let checks = Section.modules.map { section in
            Toggle(section.title, prefs.enabled.contains(section)) { [weak self] on in
                guard let self else { return }
                if section == .keyboard, on, !CGPreflightListenEventAccess() { _ = CGRequestListenEventAccess() }
                self.modify { config in
                    if on { config.enabled.insert(section) } else { config.enabled.remove(section) }
                }
            }
        }
        for i in stride(from: 0, to: checks.count, by: 3) {
            modules.append(UI.row(Array(checks[i..<i + 3]), equal: true))
        }
        modules.append(UI.divider())
        let keyboardState =
            recorder.keyboardAvailable ? "键盘统计已授权" : prefs.enabled.contains(.keyboard) ? "等待输入监控权限" : "键盘统计默认关闭"
        let access = ActionButton("输入监控设置…") {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
                NSWorkspace.shared.open(url)
            }
        }
        modules.append(UI.row([UI.label(keyboardState, weight: .medium), UI.space(), access]))
        modules.append(UI.note("只按物理键位累计次数，不记录键入的文字、顺序、剪贴板或网址。授权后请重新开启模块。应用日记会记录应用名和进程名。已关闭的模块保留原有历史。"))
        add(UI.card(modules))
        let ai = NSTextField(string: prefs.aiNames.joined(separator: ", "))
        ai.placeholderString = "用英文逗号分隔应用名称"
        let saveAI = ActionButton("保存名单") { [weak self, weak ai] in
            guard let names = ai?.stringValue else { return }
            self?.modify {
                $0.aiNames = names.replacingOccurrences(of: "，", with: ",").split(separator: ",").map {
                    $0.trimmingCharacters(in: .whitespaces)
                }.filter { !$0.isEmpty }
            }
        }
        add(
            UI.card([
                UI.title("AI 工具", symbol: "sparkles"), UI.row([ai, saveAI]),
                UI.note("按应用名称包含的关键词匹配。修改后用于新采样和关联分析，历史热图保留当时的分类。"),
            ]))
        budgetSettings()
        let history = ActionButton(recorder.importing ? "正在导入…" : "导入系统历史…", icon: "clock.arrow.circlepath") {
            [weak self] in self?.confirmHistory()
        }
        history.isEnabled = !recorder.importing
        let archive = ActionButton("导入其他 Mac…", icon: "square.and.arrow.down") { [weak self] in self?.importArchive() }
        let change = ActionButton("更改位置…", icon: "folder") { [weak self] in
            self?.pickFolder { [weak self] url in
                guard let self else { return }
                self.recorder.relocate(to: url, then: self.done)
            }
        }
        let path = UI.note(recorder.folder.path)
        path.isSelectable = true
        add(
            UI.card([
                UI.title("本地数据", symbol: "internaldrive"), path, UI.row([change, history, archive, UI.space()]),
                UI.note("所有数据存储为本机 SQLite。30 天后按小时汇总，事件保留原始时间。更改位置会复制数据库并切换到新目录，旧文件保留。使用外置系统盘时，可选择内置盘的文件夹。"),
            ]))
        let clear = ActionButton("清除所选日期…", icon: "trash") { [weak self] in self?.confirmRemoval() }
        clear.hasDestructiveAction = true
        var selection: [NSView] = [UI.title("清除历史", symbol: "trash")]
        if machines.count > 1 { selection.append(UI.row([machinePicker(), UI.space()])) }
        selection.append(
            UI.row([
                DayPicker(settingsStart) { [weak self] date in self?.settingsStart = date },
                UI.label("至"), DayPicker(settingsEnd) { [weak self] date in self?.settingsEnd = date }, UI.space(),
                clear,
            ]))
        add(UI.card(selection))
    }
    private func modify(_ change: (inout Preferences) -> Void) {
        var prefs = recorder.preferences
        change(&prefs)
        recorder.update(prefs)
        render()
    }
    private func budgetSettings() {
        let drives = recorder.latest?.drives.values.sorted { $0.name < $1.name } ?? []
        guard !drives.isEmpty else {
            add(UI.empty("记录到实体硬盘后即可设置每日、每周和每月写入预算。", icon: "externaldrive"))
            return
        }
        let index = drives.firstIndex { $0.id == (budgetID ?? driveID) } ?? 0
        let drive = drives[index]
        let budget = recorder.preferences.budgets[drive.id] ?? Budget()
        let picker = Choice(drives.map { $0.name + " · " + $0.bsd }, index: index) { [weak self] i in
            self?.budgetID = drives[i].id
            self?.render()
        }
        budgetFields = [budget.daily, budget.weekly, budget.monthly].map { v in
            let field = NSTextField(string: v == 0 ? "0" : String(v))
            field.alignment = .right
            field.fixed(74)
            return field
        }
        var fields = [NSView]()
        for (index, title) in ["每日", "每周", "每月"].enumerated() { fields += [UI.label(title), budgetFields[index]] }
        let save = ActionButton("保存预算") { [weak self] in
            guard let self else { return }
            let values = self.budgetFields.compactMap { Double($0.stringValue) }
            guard values.count == 3, values.allSatisfy({ $0.isFinite && $0 >= 0 && $0 < 1e9 }) else {
                self.message("无法保存", "请输入非负的 GB 数值。")
                return
            }
            self.modify { $0.budgets[drive.id] = Budget(daily: values[0], weekly: values[1], monthly: values[2]) }
            self.message("已保存写入预算", drive.name)
        }
        add(
            UI.card([
                UI.title("写入预算 · GB", symbol: "externaldrive", trailing: picker), UI.row(fields + [UI.space(), save]),
                UI.note("0 表示关闭。达到预算后写入事件日记并标记菜单栏。开启通知后同时发送系统提醒。预算是个人用量目标。"),
            ]))
    }
    func confirmHistory() {
        guard let window = view.window else { return }
        let panel = NSAlert()
        panel.messageText = "导入本机可用历史？"
        panel.informativeText = "从系统保留的 PowerLog、最近 10 天的 SystemStats 和诊断报告中读取已开启模块的统计。仅导入本机开始记录前的资源数据，可能包含应用名和进程名。"
        panel.addButton(withTitle: "导入")
        panel.addButton(withTitle: "取消")
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            self.recorder.importHistory { [weak self] result in
                if case .success = result { self?.recorder.defaults.set(true, forKey: "dismissedHistory") }
                self?.done(result)
            }
            self.render()
        }
    }
    private func confirmRemoval() {
        guard let window = view.window else { return }
        let range = Period.custom.interval(from: settingsStart, to: settingsEnd)
        let target = machine.flatMap { machines[$0] } ?? (machine == nil ? "全部 Mac" : "这台 Mac")
        let panel = NSAlert()
        panel.alertStyle = .warning
        panel.messageText = "清除 \(target) 的所选记录？"
        panel.informativeText =
            Fmt.date(range.start, "yyyy-MM-dd") + " 至 " + Fmt.date(range.end.addingTimeInterval(-1), "yyyy-MM-dd")
            + " 的所有模块及事件将从当前数据库永久移除。"
        panel.addButton(withTitle: "取消")
        panel.addButton(withTitle: "清除").hasDestructiveAction = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertSecondButtonReturn else { return }
            self.recorder.clear(range, machine: self.machine, then: self.done)
        }
    }
}
