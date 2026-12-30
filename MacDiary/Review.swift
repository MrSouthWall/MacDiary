import AppKit

extension Dashboard {
    func events() {
        let all = report.events
        let warnings = all.filter { $0.event?.warning == true }.count
        let panics = all.filter { $0.id.hasPrefix("panic-") }.count
        add(
            UI.grid(
                [
                    ("记录事件", "\(all.count)", "calendar"), ("需要关注", "\(warnings)", "exclamationmark.circle"),
                    ("内核崩溃", "\(panics)", "bolt.trianglebadge.exclamationmark"),
                ], tinted: true))
        if all.count <= 30 {
            add(eventList(all, limited: false))
        } else {
            let rows = all.map { row in
                DiaryTable.Row(
                    row.id,
                    [Fmt.date(row.date, "yyyy/MM/dd HH:mm:ss"), row.event?.title ?? "", row.event?.detail ?? ""])
            }
            add(
                UI.card([
                    UI.title("事件时间线"),
                    DiaryTable(["时间", "事件", "说明"], rows: rows, height: 444) { [weak self] id in
                        if let date = all.first(where: { $0.id == id })?.date { self?.review(at: date) }
                    },
                ]))
        }
        let devices = Registry.thunderbolt().sorted()
        if machine == recorder.machine, recorder.preferences.enabled.contains(.events) {
            add(
                UI.card([
                    UI.title("当前雷雳设备", symbol: "bolt.horizontal"),
                    UI.note(devices.isEmpty ? "未检测到外接雷雳设备。" : devices.joined(separator: "  ·  ")),
                ]))
        }
        add(UI.note("点按时间回到相近采样。连接中断可能来自主动推出或物理断开。系统诊断报告时间可能晚于实际故障。"))
    }

    func replay() {
        let rows = report.rows.filter { $0.event == nil }
        guard !rows.isEmpty else {
            add(UI.empty("该时段没有状态采样。可更换日期或在设置中导入系统历史。", icon: "clock.arrow.circlepath"))
            add(eventList(report.events, limited: true))
            return
        }
        let initial = replayDate.flatMap { target in
            rows.indices.min {
                abs(rows[$0].date.timeIntervalSince(target)) < abs(rows[$1].date.timeIntervalSince(target))
            }
        }
        let index = max(0, min(rows.count - 1, replayIndex ?? initial ?? rows.count - 1))
        replayIndex = index
        let slider = NSSlider(
            value: Double(index), minValue: 0, maxValue: Double(max(1, rows.count - 1)), target: self,
            action: #selector(scrub(_:)))
        slider.isContinuous = true
        slider.isEnabled = rows.count > 1
        let label = UI.label("", size: 16, weight: .semibold, color: .systemBlue)
        replayTime = label
        let prev = ActionButton("", icon: "chevron.left") { [weak self, weak slider] in
            guard let slider else { return }
            slider.doubleValue = max(0, slider.doubleValue.rounded() - 1)
            self?.scrub(slider)
        }
        let next = ActionButton("", icon: "chevron.right") { [weak self, weak slider] in
            guard let slider else { return }
            slider.doubleValue = min(Double(rows.count - 1), slider.doubleValue.rounded() + 1)
            self?.scrub(slider)
        }
        add(
            UI.card([
                UI.row([label, UI.space(), prev, next]), slider,
                UI.row([
                    UI.label(Fmt.date(rows[0].date), size: 11, color: .secondaryLabelColor), UI.space(),
                    UI.label(Fmt.date(rows[rows.count - 1].date), size: 11, color: .secondaryLabelColor),
                ]),
            ]))
        let details = UI.column([], gap: 16)
        replayDetail = details
        add(details)
        fetchReplay(rows[index])
    }
    @objc private func scrub(_ slider: NSSlider) {
        let rows = report.rows
        let index = min(rows.count - 1, max(0, Int(slider.doubleValue.rounded())))
        guard rows.indices.contains(index), index != replayIndex else { return }
        replayIndex = index
        fetchReplay(rows[index])
    }
    private func fetchReplay(_ stub: Frame) {
        let selection = replayIndex
        recorder.work({ store in (try store.entry(stub), try store.related(to: stub)) }) { [weak self] result in
            guard let self, self.section == .replay, selection == self.replayIndex else { return }
            switch result {
            case .success(let pair): self.drawReplay(pair.0, related: pair.1)
            case .failure(let error): self.replayTime?.stringValue = error.localizedDescription
            }
        }
    }
    private func drawReplay(_ frame: Frame, related: [Frame]) {
        guard let details = replayDetail else { return }
        for child in details.arrangedSubviews { child.removeFromSuperview() }
        var origin: String
        switch frame.origin {
        case .live: origin = "本地采样"
        case .powerLog: origin = "PowerLog · 小时分摊"
        case .hour: origin = "每小时汇总"
        case .systemStats: origin = "SystemStats"
        case .event: origin = "事件"
        }
        if machine == nil { origin += " · " + (machines[frame.machine] ?? "") }
        replayTime?.stringValue = Fmt.date(frame.date, "yyyy/MM/dd  HH:mm:ss") + "    " + origin
        let v = frame.stats
        UI.append(
            UI.grid(
                [
                    ("CPU", v.text(.cpu), "cpu"), ("内存", v.text(.memory), "memorychip"),
                    ("Swap", v.text(.swap), "arrow.triangle.2.circlepath"), ("读取", v.text(.read), "arrow.down.circle"),
                    ("写入", v.text(.write), "arrow.up.circle"), ("内存压力", v.text(.pressure), "gauge"),
                ], tinted: true), to: details)
        if !frame.drives.isEmpty {
            let measures: [Metric] = [.read, .write, .temperature, .health, .latency]
            let drives = frame.drives.values.sorted { $0.name < $1.name }.map { drive in
                DiaryTable.Row(drive.id, [drive.name] + measures.map(drive.stats.text), measures.map(drive.stats.n))
            }
            UI.append(
                UI.card([UI.title("实体硬盘"), DiaryTable(["名称"] + measures.map(\.title), rows: drives, height: 180)]),
                to: details)
        }
        var apps = frame.groups
        if frame.origin == .systemStats,
            let power = related.first(where: { row in
                row.machine == frame.machine && row.origin == .powerLog
                    && Calendar.current.isDate(row.date, equalTo: frame.date, toGranularity: .hour)
            })
        {
            apps = power.groups
        }
        let metrics: [Metric] = [.cpu, .memory, .read, .write]
        let rows = apps.values.sorted { $0.stats.n(.write) > $1.stats.n(.write) }.map { app in
            DiaryTable.Row(app.name, [app.name] + metrics.map(app.stats.text), metrics.map(app.stats.n))
        }
        if !rows.isEmpty {
            let title = frame.origin == .systemStats ? "同一小时的进程组 · PowerLog" : "应用与进程"
            UI.append(
                UI.card([UI.title(title), DiaryTable(["名称"] + metrics.map(\.title), rows: rows, height: 264)]),
                to: details)
        }
        let near = related.filter {
            $0.event != nil && $0.machine == frame.machine && abs($0.date.timeIntervalSince(frame.date)) <= 900
        }
        if !near.isEmpty { UI.append(eventList(near, limited: false), to: details) }
        if let target = replayDate {
            UI.append(UI.note("定位时间 " + Fmt.date(target, "HH:mm:ss") + "，显示最接近的已记录采样。未采集的时段无法还原。"), to: details)
        }
    }

    func annual() {
        let v = report.total.stats
        let metrics: [Metric] = [.keys, .clicks, .awake, .write, .ai, .active]
        let choice = Choice(metrics.map(\.title), index: metrics.firstIndex(of: yearMetric) ?? 0) { [weak self] i in
            self?.yearMetric = metrics[i]
            self?.render()
        }
        let heatmap = YearMap(year: year, days: report.days, metric: yearMetric)
        let info = UI.label("移到日期上查看统计，点按回到当天。", size: 12, color: .secondaryLabelColor)
        heatmap.onHover = { [weak info] text in info?.stringValue = text }
        heatmap.selected = { [weak self] date in
            self?.from = date
            self?.to = date
            self?.select(.custom)
            self?.navigate(.overview)
        }
        add(UI.card([UI.title("年度热图", symbol: "calendar", trailing: choice), heatmap, info]))
        add(
            UI.grid(
                [
                    ("使用时间", v.text(.awake), "clock"), ("活跃时间", v.text(.active), "bolt"),
                    ("AI 工具", v.text(.ai), "sparkles"), ("键盘敲击", v.text(.keys), "keyboard"),
                    ("鼠标点击", v.text(.clicks), "computermouse"), ("硬盘写入", v.text(.write), "externaldrive"),
                ], tinted: true))
        let measured = report.days.values.filter { $0.stats[yearMetric] != nil }
        if let peak = measured.max(by: { $0.stats.n(yearMetric) < $1.stats.n(yearMetric) }) {
            let cal = Calendar.current
            let grouped = Dictionary(grouping: measured, by: { cal.component(.weekday, from: $0.date) })
            let averages = grouped.mapValues { days in
                days.reduce(0.0) { $0 + $1.stats.n(yearMetric) } / Double(days.count)
            }
            let weekday = averages.max { $0.value < $1.value }?.key ?? 1
            let mean = v.n(yearMetric) / Double(measured.count)
            add(
                UI.card([
                    UI.title("习惯回顾 · " + yearMetric.title),
                    UI.details([
                        ("有记录的天数", "\(measured.count) 天"), ("日均", yearMetric.format(mean)),
                        ("最高一天", Fmt.date(peak.date, "M 月 d 日") + " · " + peak.stats.text(yearMetric)),
                        ("日均最高", ["星期日", "星期一", "星期二", "星期三", "星期四", "星期五", "星期六"][weekday - 1]),
                    ]),
                ]))
            add(chart("年度趋势", [yearMetric]))
        } else {
            add(UI.empty("该年度暂无这项统计。"))
        }
        processTable(.foreground)
    }

    func compare() {
        let active = report.groups.values.filter { $0.stats.n(.foreground) > 0 }.sorted {
            $0.stats.n(.foreground) > $1.stats.n(.foreground)
        }
        let apps = active.map(\.name)
        let value = compareApp.flatMap { apps.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        let control = Choice(["全部 AI 工具"] + apps, index: value) { [weak self] i in
            self?.compareApp = i == 0 ? nil : apps[i - 1]
            self?.render()
        }
        control.widthAnchor.constraint(lessThanOrEqualToConstant: 205).isActive = true
        let picker = DayPicker(comparison) { [weak self] day in
            self?.comparison = day
            self?.render()
        }
        add(
            UI.card([
                UI.title("使用前后对比", symbol: "arrow.left.arrow.right"),
                UI.row([control, UI.space(), UI.label("分界日期"), picker]),
                UI.note("按所选范围内实际有记录的日期计算日均值，分界日计入后段。AI 工具名单可在设置中修改。"),
            ]))
        let days = report.days.values.sorted { $0.date < $1.date }
        let split = Calendar.current.startOfDay(for: comparison)
        let before = days.filter { $0.date < split }
        let after = days.filter { $0.date >= split }
        let prefs = recorder.preferences
        func selected(_ app: AppUsage) -> Bool { value == 0 ? prefs.isAI(app.name) : app.name == apps[value - 1] }
        func appSum(_ day: Frame, _ metric: Metric) -> Double {
            day.apps.values.filter(selected).reduce(0) { $0 + $1.stats.n(metric) }
        }
        let fields: [(String, Metric, Bool)] = [
            ("工具前台时间", .foreground, true), ("工具写入", .write, true), ("键盘次数", .keys, false), ("活跃时间", .active, false),
            ("整机写入", .write, false), ("内存换出", .swapOut, false),
        ]
        if !before.isEmpty && !after.isEmpty {
            let rows = fields.map { title, key, isApp -> DiaryTable.Row in
                func mean(_ group: [Frame]) -> Double? {
                    let values = group.compactMap { day -> Double? in
                        if !isApp { return day.stats[key] }
                        guard day.apps.values.contains(where: { $0.stats[key] != nil }) else { return nil }
                        return appSum(day, key)
                    }
                    return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
                }
                let a = mean(before)
                let b = mean(after)
                let change = (a ?? 0) > 0 && b != nil ? String(format: "%+.1f%%", (b! / a! - 1) * 100) : "—"
                return DiaryTable.Row(title, [title, key.format(a), key.format(b), change])
            }
            add(
                UI.card([
                    UI.title("日均变化"),
                    DiaryTable(["指标", "之前 · \(before.count) 天", "之后 · \(after.count) 天", "变化"], rows: rows),
                ]))
        } else {
            let all = ActionButton("查看全部历史") { [weak self] in
                self?.comparison = Calendar.current.date(byAdding: .day, value: -2, to: Date())!
                self?.select(.all)
            }
            add(UI.card([UI.row([UI.note("分界日前后都需要有记录。可扩大时间范围并调整日期。"), UI.space(), all])]))
        }
        let daily = days.reversed().map { day in
            let id = String(day.date.timeIntervalSince1970)
            let foreground =
                day.apps.values.contains { $0.stats[.foreground] != nil } ? Fmt.time(appSum(day, .foreground)) : "—"
            let write = day.apps.values.contains { $0.stats[.write] != nil } ? Fmt.bytes(appSum(day, .write)) : "—"
            return DiaryTable.Row(
                id,
                [
                    Fmt.date(day.date, "yyyy/MM/dd"), foreground, write, day.stats.text(.write), day.stats.text(.keys),
                    day.stats.text(.swapOut),
                ],
                [
                    appSum(day, .foreground), appSum(day, .write), day.stats.n(.write), day.stats.n(.keys),
                    day.stats.n(.swapOut),
                ])
        }
        add(
            UI.card([
                UI.title("逐日对照"),
                DiaryTable(["日期", "工具时间", "工具写入", "整机写入", "按键", "换出"], rows: daily, height: 238) { [weak self] id in
                    if let seconds = Double(id) { self?.review(at: Date(timeIntervalSince1970: seconds)) }
                },
            ]))
        let simultaneous = report.total.loadByForegroundApp ?? [:]
        let table = simultaneous.sorted { $0.value.n(.memoryPeak) > $1.value.n(.memoryPeak) }.map { name, v in
            DiaryTable.Row(
                name, [name, v.text(.memoryPeak), v.text(.active), v.text(.write), v.text(.swapOut)],
                [v.n(.memoryPeak), v.n(.active), v.n(.write), v.n(.swapOut)])
        }
        add(
            UI.card([
                UI.title("应用在前台时的系统负载"), DiaryTable(["应用", "内存峰值", "压力偏高", "同期写入", "换出"], rows: table, height: 235),
                UI.note("同一采样区间可包含多个前台应用。这里展示同期整机负载，行之间有重叠，无法据此推断因果。"),
            ]))
    }
}
