import AppKit
import ServiceManagement
import UserNotifications

extension Dashboard {
    func historyButton() -> NSButton {
        let button = ActionButton(recorder.importing ? "正在导入…" : "导入系统历史…", icon: "clock.arrow.circlepath") {
            [weak self] in self?.confirmHistory()
        }
        button.isEnabled = !recorder.importing
        return button
    }
    func settings() {
        if detail == .rules {
            budgetSettings()
            aiSettings()
            return
        }
        if detail == .data {
            dataSettings()
            return
        }
        let prefs = recorder.preferences
        let levels = SamplingLevel.allCases
        let speed = NSSegmentedControl(labels: levels.map(\.title), trackingMode: .selectOne,
                                       target: self, action: #selector(changeSamplingLevel(_:)))
        speed.selectedSegment = levels.firstIndex(of: prefs.samplingLevel) ?? 1
        speed.setAccessibilityLabel("采样频率")
        for (index, level) in levels.enumerated() {
            speed.setWidth(54, forSegment: index)
            speed.setToolTip(level.intervals.description, forSegment: index)
        }
        let guide = UI.info(label: "如何选择采样频率") { [selected = prefs.samplingLevel] in
            Dashboard.samplingGuide(selected)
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
        let sampling = prefs.samplingLevel.intervals
        let metrics = StatusMetric.allCases
        let metricPicker = Choice(metrics.map { $0.title(in: prefs.enabled) },
                                  index: metrics.firstIndex(of: prefs.statusMetric) ?? 0) { [weak self] index in
            self?.modify { $0.statusMetric = metrics[index] }
        }
        metricPicker.setAccessibilityLabel("菜单栏显示")
        metricPicker.autoenablesItems = false
        for (index, metric) in metrics.enumerated() {
            metricPicker.item(at: index)?.isEnabled = metric.available(in: prefs.enabled)
        }
        let icons = StatusIcon.allCases
        let iconPicker = NSSegmentedControl()
        iconPicker.segmentCount = icons.count
        iconPicker.trackingMode = .selectOne
        iconPicker.target = self
        iconPicker.action = #selector(changeStatusIcon(_:))
        iconPicker.setAccessibilityLabel("菜单栏图标")
        for (index, icon) in icons.enumerated() {
            iconPicker.setImage(icon.image(size: 18), forSegment: index)
            iconPicker.setToolTip(icon.title, forSegment: index)
            iconPicker.setWidth(32, forSegment: index)
        }
        iconPicker.selectedSegment = icons.firstIndex(of: prefs.statusIcon) ?? 0
        func controlRow(_ controls: [NSView], equal: Bool = false) -> NSView {
            UI.row(controls, equal: equal).fixed(nil, UI.Space.page)
        }
        var top = [
            UI.title("后台记录", symbol: "waveform.path.ecg",
                help: "关闭窗口后继续记录。默认使用标准频率。\n\n" + sampling.description
                    + "\n\n屏幕休眠、低电量模式或热压力较高时，应用流量和温度探测间隔至少为 5 分钟。键鼠及设备事件按发生时间统计。"),
            controlRow([UI.label("采样频率"), UI.space(), speed, guide]),
            controlRow([UI.label("菜单栏显示"), UI.space(), metricPicker]),
            controlRow([UI.label("菜单栏图标"), UI.space(), iconPicker]),
        ]
        if #available(macOS 13, *) {
            let login = Toggle("登录 Mac 时自动启动", SMAppService.mainApp.status == .enabled) { [weak self] on in
                do {
                    if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                    if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
                } catch { self?.message("无法调整登录启动", error.localizedDescription) }
                self?.render()
            }
            top.append(controlRow([login, UI.space()]))
        } else {
            top.append(controlRow([UI.label("可在系统偏好设置的登录项中添加 MacDiary。", .secondary)]))
        }
        top.append(controlRow([notifications, UI.space()]))
        top.append(UI.divider())
        top.append(controlRow([UI.icon("clock", 15, color: .secondaryLabelColor),
                               UI.label("每 \(sampling.sampleTime) 记录一次系统与应用资源", .secondary), UI.space()]))

        var modules = [UI.title("统计模块", symbol: "switch.2",
            help: "关闭模块后保留已有记录。应用日记会记录应用名和进程名。与事件日记同时开启时，记录前台切换、应用启动退出和可访问的崩溃报告时间。键盘日记平时仅汇总次数，开启应用日记后可按应用筛选。手动录制的演示与导入的按键顺序在键盘日记的「数据」中单独管理。")]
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
            modules.append(controlRow(Array(checks[i..<i + 3]), equal: true))
        }
        modules.append(UI.divider())
        let keyboardState =
            prefs.enabled.contains(.keyboard) && !recorder.keyboardAvailable && !recorder.paused
            ? "授权后请返回键盘日记" : "日常统计不保存按键顺序"
        let access = ActionButton("输入监控设置…") {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
                NSWorkspace.shared.open(url)
            }
        }
        access.isHidden = !prefs.enabled.contains(.keyboard)
        modules.append(controlRow([UI.icon("lock.shield", 15, color: .secondaryLabelColor),
            UI.label(keyboardState, .secondary), UI.space(), access]))
        add(UI.pair(UI.card(top), UI.card(modules)))

        func destination(_ detail: Detail, symbol: String, description: String) -> NSView {
            UI.card([controlRow([UI.icon(symbol), detailLink(detail), UI.space()]),
                     UI.label(description, .secondary)], gap: UI.Space.small)
        }
        add(UI.pair(
            destination(.rules, symbol: "slider.horizontal.3", description: "AI 工具关键词、硬盘写入预算"),
            destination(.data, symbol: "internaldrive", description: "导入记录、存储位置、清除历史")
        ))
    }

    private static func samplingGuide(_ selected: SamplingLevel) -> NSView {
        let width: CGFloat = 328
        func note(_ text: String, _ style: UI.Style = .body) -> NSTextField {
            let label = UI.wrapping(text, style)
            label.preferredMaxLayoutWidth = width
            return label
        }
        var rows: [NSView] = [UI.label("如何选择采样频率", .title)]
        for level in SamplingLevel.allCases {
            let advice: String
            switch level {
            case .low: advice = "用电池或只看长期趋势时选这档，写入量最少。"
            case .standard: advice = "适合日常记录，兼顾趋势细节和后台开销。"
            case .high: advice = "适合临时排查卡顿，CPU 开销和写入量较高。"
            }
            let title = level == .standard ? level.title + "（默认）" : level.title
            let name = UI.label(title, .heading)
            var heading: [NSView] = [name]
            if level == selected {
                name.setAccessibilityLabel(title + "，当前选中")
                heading.append(UI.icon("checkmark.circle.fill", 14, color: .controlAccentColor))
            }
            let timing = level.intervals
            heading.append(UI.space())
            heading.append(UI.label("每 \(timing.sampleTime) · 每小时 \(timing.samplesPerHour) 次", .secondary))
            rows.append(UI.column([UI.row(heading, gap: UI.Space.tight), note(advice)], gap: UI.Space.tight))
        }
        rows.append(note("以上频率适用于系统与应用资源。应用流量、温度等单独采样，键鼠计数不受影响。菜单栏独立刷新，实时读数不写入日记。", .secondary))
        rows.append(UI.divider())
        // Medians from Tests/run.sh --sampling (5 standard, 3 per other level). Deltas compare
        // CPU seconds (including nettop) and process writes to standard.
        func comparison(_ title: String, _ values: [String], header: Bool = false) -> NSView {
            let cells = values.map { value in
                let cell = UI.label(value, header ? .caption : .amount)
                cell.alignment = .right
                return cell
            }
            return UI.row([UI.label(title, header ? .caption : .emphasis).fixed(42), UI.row(cells, equal: true)])
        }
        rows.append(UI.column([
            comparison("档位", ["单核占用", "CPU 耗时", "写入量"], header: true),
            comparison(SamplingLevel.low.title, ["0.010%", "−72%", "−71%"]),
            comparison(SamplingLevel.standard.title, ["0.037%", "基准", "基准"]),
            comparison(SamplingLevel.high.title, ["0.117%", "+219%", "+66%"]),
        ], gap: UI.Space.small))
        rows.append(note("增减幅度相对标准档。单核占用按每小时采样的 CPU 耗时折算。写入量取自系统进程统计，受缓存影响较大。数据来自一台 Mac 的加速测试，仅供参考。", .secondary))
        return UI.column(rows).fixed(width)
    }

    @objc private func changeStatusIcon(_ control: NSSegmentedControl) {
        let icons = StatusIcon.allCases
        guard icons.indices.contains(control.selectedSegment) else { return }
        var prefs = recorder.preferences
        prefs.statusIcon = icons[control.selectedSegment]
        recorder.update(prefs)
    }

    @objc private func changeSamplingLevel(_ control: NSSegmentedControl) {
        let levels = SamplingLevel.allCases
        guard levels.indices.contains(control.selectedSegment) else { return }
        let level = levels[control.selectedSegment]
        guard level != recorder.preferences.samplingLevel else { return }
        modify { $0.samplingLevel = level }
    }

    private func aiSettings() {
        let prefs = recorder.preferences
        let ai = NSTextField(string: prefs.aiNames.joined(separator: ", "))
        ai.placeholderString = "用逗号分隔应用名称"
        ai.setAccessibilityLabel("AI 工具关键词")
        ai.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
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
                UI.title("AI 工具关键词", symbol: "sparkles", help: "用逗号分隔应用名称关键词。修改后用于新采样和关联分析，历史热图保留原有分类。"),
                UI.row([ai, saveAI]),
            ]))
    }
    private func dataSettings() {
        let history = historyButton()
        let archive = ActionButton("导入其他 Mac…", icon: "square.and.arrow.down") { [weak self] in self?.importArchive() }
        let change = ActionButton("更改位置…", icon: "folder") { [weak self] in
            self?.pickFolder { [weak self] url in
                guard let self else { return }
                self.recorder.relocate(to: url, then: self.done)
            }
        }
        change.toolTip = "复制数据库并切换到新位置，旧文件保留"
        let path = UI.label(recorder.folder.path, .secondary)
        path.lineBreakMode = .byTruncatingMiddle
        path.toolTip = recorder.folder.path
        path.isSelectable = true
        add(
            UI.card([
                UI.title("本地数据", symbol: "internaldrive",
                    help: "详细采样保留 30 天，之后按小时汇总。事件保留原始时间。更改位置会复制数据库，旧文件保留。",
                    trailing: UI.row([history, archive])),
                UI.row([path, change]),
                UI.row([UI.label("键盘回放库单独管理，导出、迁移或清除日记均不影响它。", .secondary),
                        UI.space(), jump("键盘日记", .keyboard)]),
            ]))
        let status = UI.column([])
        samplingStatus = status
        if let frame = recorder.latest {
            populateSamplingStatus(status, frame: frame)
        } else {
            status.addArrangedSubview(UI.label("等待本机采样", .secondary))
        }
        add(UI.card([status]))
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
    func populateSamplingStatus(_ status: NSStackView, frame: Frame) {
        for item in status.arrangedSubviews { item.removeFromSuperview() }
        let title = recorder.paused ? "本机最近采样 · 已暂停" : "本机最近采样"
        status.addArrangedSubview(UI.title(title, symbol: "waveform.path.ecg",
            trailing: UI.label(Fmt.date(frame.date, "MM/dd HH:mm:ss"), .secondary)))
        var fields: [(String, String)] = []
        let stats = frame.stats
        let enabled = recorder.preferences.enabled
        func reading(_ section: Section, _ key: Metric, _ missing: String = "暂无读数") {
            guard enabled.contains(section) else { return }
            fields.append((section.title, stats[key] == nil ? missing : stats.text(key)))
        }
        reading(.keyboard, .keys, recorder.keyboardAvailable ? "等待采样" : "未监听")
        reading(.mouse, .clicks)
        if enabled.contains(.apps) { fields.append(("应用与进程", "\(frame.apps.count) 项")) }
        if enabled.contains(.disks) { fields.append(("实体硬盘", "\(frame.drives.count) 块")) }
        reading(.performance, .cpu)
        reading(.memory, .memory)
        if enabled.contains(.network) {
            fields.append(("网络接口", frame.telemetry?.interfaces.isEmpty == false
                ? "\(frame.telemetry?.interfaces.count ?? 0) 个" : "等待计数"))
        }
        reading(.battery, .level, "无电池读数")
        if !fields.isEmpty { status.addArrangedSubview(UI.details(fields)) }
        if let extra = frame.telemetry {
            if let date = extra.thermalAt {
                status.addArrangedSubview(UI.line("温度与风扇", Fmt.date(date, "HH:mm:ss") + " · \(extra.sensors?.count ?? 0) 路"))
            }
            if let date = extra.trafficAt {
                status.addArrangedSubview(UI.line("应用流量", Fmt.date(date, "HH:mm:ss") + (extra.trafficFailed == true ? " · 失败" : " · 成功")))
            }
        }
        for drive in frame.drives.values.sorted(by: { $0.bsd < $1.bsd }) {
            if let smart = drive.smart { status.addArrangedSubview(UI.line(drive.bsd + " · SMART", smart.summary)) }
        }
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
            add(UI.card([UI.title("写入预算", symbol: "externaldrive", trailing: UI.label("暂无实体硬盘采样", .secondary))]))
            return
        }
        let index = drives.firstIndex { $0.id == (budgetID ?? driveID) } ?? 0
        let drive = drives[index]
        let budget = recorder.preferences.budgets[drive.id] ?? Budget()
        let picker = Choice(drives.map { $0.name + " · " + $0.bsd }, index: index) { [weak self] i in
            self?.budgetID = drives[i].id
            self?.render()
        }
        picker.widthAnchor.constraint(lessThanOrEqualToConstant: 320).isActive = true
        budgetFields = [budget.daily, budget.weekly, budget.monthly].map { v in
            let field = NSTextField(string: v == 0 ? "0" : String(v))
            field.alignment = .right
            field.fixed(74)
            field.toolTip = "单位 GB，填 0 关闭"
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
                UI.title("写入预算 · GB", symbol: "externaldrive", help: "达到预算后记录事件并标记菜单栏。开启通知后会收到提醒。", trailing: picker),
                UI.row(fields + [UI.label("0 为关闭", .caption), UI.space(), save]),
            ]))
    }
    func confirmHistory() {
        guard let window = view.window else { return }
        let panel = NSAlert()
        panel.messageText = "导入本机可用历史？"
        panel.informativeText = "从系统保留的 PowerLog、最近 10 天的 SystemStats 和诊断报告（含应用崩溃）中读取已开启模块的统计。仅导入本机开始记录前的资源数据，可能包含应用名和进程名。"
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
            + " 的汇总、采样和事件将从当前数据库永久移除。键盘回放记录与备份会保留。"
        panel.addButton(withTitle: "取消")
        panel.addButton(withTitle: "清除").hasDestructiveAction = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertSecondButtonReturn else { return }
            self.recorder.clear(range, machine: self.machine, then: self.done)
        }
    }
}
