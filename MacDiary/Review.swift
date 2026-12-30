import AppKit

extension Dashboard {
    func events() {
        let local = machine == recorder.machine && recorder.preferences.enabled.contains(.events)
        if detail == .devices, local {
            let devices = Registry.thunderbolt().sorted()
            if devices.isEmpty { add(UI.empty("未连接雷雳设备", icon: "bolt.horizontal")) }
            for name in devices { add(UI.card([UI.title(name, symbol: "bolt.horizontal")])) }
            return
        }
        let all = report.events
        let warnings = all.filter { $0.event?.warning == true }
        let panics = all.filter { $0.id.hasPrefix("panic-") }
        let activity = eventFilter == 3
        let labels = activity ? ["系统事件", "需要关注", "内核崩溃", "应用活动"]
            : ["系统事件  \(all.count)", "需要关注  \(warnings.count)", "内核崩溃  \(panics.count)", "应用活动"]
        let filters = NSSegmentedControl(
            labels: labels,
            trackingMode: .selectOne, target: self, action: #selector(filterEvents(_:)))
        filters.setAccessibilityLabel("事件筛选")
        filters.selectedSegment = eventFilter
        var tools: [NSView] = [filters, UI.space()]
        if local { tools.append(detailLink(.devices)) }
        add(UI.row(tools))
        if activity {
            let size = Self.activityPageSize
            let newer = ActionButton("较新") { [weak self] in
                guard let self else { return }
                self.activityOffset = max(0, self.activityOffset - size)
                self.reload()
            }
            let older = ActionButton("较早") { [weak self] in
                guard let self else { return }
                self.activityOffset += size
                self.reload()
            }
            newer.isEnabled = activityOffset > 0
            older.isEnabled = all.count > size
            add(UI.row([UI.label("启动、退出与前台切换随采样保存", .secondary), UI.space(),
                        newer, UI.label("第 \(activityOffset / size + 1) 页", .secondary), older]))
        }
        let events = activity ? Array(all.prefix(Self.activityPageSize)) : [all, warnings, panics][eventFilter]
        guard !events.isEmpty else {
            let text = ["这段时间暂无事件", "这段时间没有需要关注的事件", "这段时间没有内核崩溃记录"]
            add(UI.empty(activity ? "这段时间暂无应用活动" : text[eventFilter], icon: eventFilter == 0 ? "calendar" : "checkmark.circle"))
            return
        }
        if events.count <= 30 && !activity {
            add(eventList(events, limited: false))
        } else {
            let rows = events.map { row in
                let name = (row.event?.warning == true ? "⚠︎  " : "") + (row.event?.title ?? "")
                let detail = (machine == nil ? (machines[row.machine] ?? "") + "  " : "") + (row.event?.detail ?? "")
                return DiaryTable.Row(row.id, [Fmt.date(row.date, activity ? "MM/dd HH:mm:ss.SSS" : "yyyy/MM/dd HH:mm:ss"), name, detail])
            }
            add(UI.card([
                UI.title("事件时间线", symbol: "calendar"),
                DiaryTable(["时间", "事件", "说明"], rows: rows, height: 444) { [weak self] id in
                    if let date = events.first(where: { $0.id == id })?.date { self?.review(at: date) }
                },
            ]))
        }
    }

    @objc private func filterEvents(_ control: NSSegmentedControl) {
        guard (0...3).contains(control.selectedSegment) else { return }
        let refresh = eventFilter == 3 || control.selectedSegment == 3
        eventFilter = control.selectedSegment
        activityOffset = 0
        if refresh { reload() } else { render(top: true) }
    }

    func immersionButton() -> NSButton {
        let button = ActionButton("沉浸回放", icon: "arrow.up.left.and.arrow.down.right") {}
        button.actionBlock = { [weak self, weak button] in
            guard let self, let player = self.player, let button else { return }
            self.view.layoutSubtreeIfNeeded()
            let inset = player.convert(player.bounds, to: self.page).minY + UI.Space.page
            player.toggleImmersion(in: self.view.safeAreaLayoutGuide, inset: inset)
            if player.isImmersive {
                player.details.removeFromSuperview()
            } else {
                self.add(player.details)
            }
            button.title = player.isImmersive ? "退出沉浸" : "沉浸回放"
            let icon = player.isImmersive ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
            button.image = NSImage(systemSymbolName: icon, accessibilityDescription: button.title)
            button.keyEquivalent = player.isImmersive ? "\u{1b}" : ""
            button.keyEquivalentModifierMask = []
            self.view.layoutSubtreeIfNeeded()
            self.scroll.contentView.scroll(to: NSPoint(x: 0, y: -self.scroll.contentInsets.top))
            self.scroll.reflectScrolledClipView(self.scroll.contentView)
        }
        return button
    }

    func replay() {
        let rows = report.rows
        guard !rows.isEmpty else {
            add(UI.empty("这段时间暂无采样", icon: "clock.arrow.circlepath", action: jump("数据设置", .settings)))
            return
        }
        let initial = replayDate.flatMap { target in rows.nearest(to: target) { $0.date } }
        let index = max(0, min(rows.count - 1, replayIndex ?? initial ?? rows.count - 1))
        let player = ReplayPlayer(rows: rows, index: index)
        self.player = player
        player.onSelect = { [weak self] index in
            self?.replayDate = nil
            self?.fetchReplay(index)
        }
        add(player)
        add(player.details)
        fetchReplay(index)
    }

    private func fetchReplay(_ index: Int) {
        guard report.rows.indices.contains(index) else { return }
        replayIndex = index
        let stub = report.rows[index]
        replayRequest?.cancel()
        replayRequest = recorder.read({ store in (try store.entry(stub), try store.related(to: stub)) }) { [weak self] result in
            guard let self, let player = self.player, player.index == index else { return }
            self.replayRequest = nil
            for child in player.details.arrangedSubviews { child.removeFromSuperview() }
            switch result {
            case .success(let pair): self.drawReplay(pair.0, related: pair.1, in: player)
            case .failure(let error): player.showError(error)
            }
        }
    }
    private func drawReplay(_ frame: Frame, related: [Frame], in player: ReplayPlayer) {
        var origin: String
        switch frame.origin {
        case .live: origin = "本地采样"
        case .powerLog: origin = "PowerLog · 小时分摊"
        case .hour: origin = "每小时汇总"
        case .systemStats: origin = "SystemStats"
        case .event: origin = "事件"
        }
        if machine == nil { origin += " · " + (machines[frame.machine] ?? frame.machine) }
        if let target = replayDate { origin += " · 定位 " + Fmt.date(target, "HH:mm:ss") }
        var apps = frame.groups
        if frame.origin == .systemStats,
            let power = related.first(where: { row in
                row.machine == frame.machine && row.origin == .powerLog
                    && Calendar.current.isDate(row.date, equalTo: frame.date, toGranularity: .hour)
            })
        {
            apps = power.groups
        }
        player.display(frame, origin: origin, apps: apps)
        player.populateDetails { [weak self] details in
            self?.drawReplayDetails(frame, apps: apps, related: related, in: details)
        }
    }
    private func drawReplayDetails(_ frame: Frame, apps: [String: AppUsage], related: [Frame], in details: NSStackView) {
        let v = frame.stats
        var summary: [NSView] = []
        if let cpu = RatioRing.share(v[.cpu], of: 100) {
            summary.append(RatioRing("CPU", fraction: cpu, color: .systemBlue, size: 88))
        }
        let readings = [Metric.memory, .swap, .pressure, .sampleSpan].compactMap { key -> NSView? in
            guard v[key] != nil else { return nil }
            return UI.line(key.title, v.text(key))
        }
        if !readings.isEmpty { summary.append(UI.column(readings, gap: UI.Space.small)) }
        if summary.count == 1 && summary.first is RatioRing { summary.append(UI.space()) }
        let system = summary.isEmpty ? nil : UI.card([UI.row(summary, gap: UI.Space.section)], tinted: true)
        var transfers = [NSView]()
        for keys in [[Metric.read, .write], [.down, .up]] {
            let io = keys.compactMap { key in v[key].map { (key.title, $0, key.format($0)) } }
            if io.count == 2 {
                transfers.append(UI.distribution(io))
            } else if let item = io.first {
                transfers.append(UI.line(item.0, item.2))
            }
        }
        let traffic = transfers.isEmpty ? nil : UI.card(transfers)
        if let system, let traffic {
            UI.append(UI.pair(system, traffic), to: details)
        } else if let card = system ?? traffic {
            UI.append(card, to: details)
        }

        var tables = [NSView]()
        if !frame.drives.isEmpty {
            let measures: [Metric] = [.read, .write, .temperature, .health, .latency]
            let drives = frame.drives.values.sorted { $0.name < $1.name }.map { drive in
                DiaryTable.Row(drive.id, [drive.name] + measures.map(drive.stats.text), measures.map(drive.stats.n))
            }
            tables.append(UI.card([UI.title("实体硬盘", symbol: "externaldrive"),
                                   DiaryTable(["名称"] + measures.map(\.title), rows: drives, height: 180, barColumn: 2)]))
        }
        let metrics: [Metric] = [.cpu, .memory, .read, .write]
        let rows = apps.values.sorted {
            let a = $0.stats.n(.write), b = $1.stats.n(.write)
            return a == b ? $0.name < $1.name : a > b
        }.map { app in
            DiaryTable.Row(app.name, [app.name] + metrics.map(app.stats.text), metrics.map(app.stats.n))
        }
        if !rows.isEmpty {
            let title = frame.origin == .systemStats ? "同一小时的进程组 · PowerLog" : "应用与进程"
            tables.append(UI.card([UI.title(title, symbol: "square.stack.3d.up"),
                                   DiaryTable(["名称"] + metrics.map(\.title), rows: rows, height: 264, barColumn: 4)]))
        }
        if tables.count == 2 {
            UI.append(UI.pair(tables[0], tables[1], minimumWidth: 602), to: details)
        } else if let table = tables.first {
            UI.append(table, to: details)
        }
        let near = related.filter {
            $0.event != nil && $0.machine == frame.machine && abs($0.date.timeIntervalSince(frame.date)) <= 900
        }
        if !near.isEmpty { UI.append(eventList(near, limited: false), to: details) }
    }

    func annual() {
        let v = report.total.stats
        let metrics: [Metric] = [.keys, .clicks, .awake, .write, .ai, .active]
        let choice = Choice(metrics.map(\.title), index: metrics.firstIndex(of: yearMetric) ?? 0) { [weak self] i in
            self?.yearMetric = metrics[i]
            self?.render()
        }
        let heatmap = YearMap(year: year, days: report.days, metric: yearMetric)
        let summary = yearMetric.title + "  " + v.text(yearMetric)
        let info = UI.label(summary, .amount)
        heatmap.onHover = { [weak info] text in info?.stringValue = text ?? summary }
        heatmap.selected = { [weak self] date in self?.visit(.overview, from: date, to: date) }
        add(UI.card([UI.title("年度热图", symbol: "calendar", trailing: choice), heatmap, UI.row([info, UI.space(), UI.heatScale()])]))
        if metrics.contains(where: { v[$0] != nil }) {
            add(UI.grid([
                ("使用时间", v.text(.awake), "clock"), ("活跃时间", v.text(.active), "bolt"),
                ("AI 工具", v.text(.ai), "sparkles"), ("键盘敲击", v.text(.keys), "keyboard"),
                ("鼠标点击", v.text(.clicks), "computermouse"), ("硬盘写入", v.text(.write), "externaldrive"),
            ], tinted: true))
        }
        let measured = report.days.values.filter { $0.stats[yearMetric] != nil }
        if let peak = measured.max(by: { $0.stats.n(yearMetric) < $1.stats.n(yearMetric) }) {
            let cal = Calendar.current
            let grouped = Dictionary(grouping: measured, by: { cal.component(.weekday, from: $0.date) })
            let averages = grouped.mapValues { days in
                days.reduce(0.0) { $0 + $1.stats.n(yearMetric) } / Double(days.count)
            }
            let mean = v.n(yearMetric) / Double(measured.count)
            if measured.count > 1 {
                var review: [NSView] = [
                    UI.title("习惯回顾 · " + yearMetric.title, help: "按星期比较日均值，只统计有这项记录的日期。",
                             trailing: UI.label("已记录 \(measured.count) 天", .caption)),
                ]
                if averages.count > 1 { review.append(UI.weekdays(averages, metric: yearMetric)) }
                review.append(UI.details([
                    ("日均", yearMetric.format(mean)),
                    ("最高一天", Fmt.date(peak.date, "M 月 d 日") + " · " + peak.stats.text(yearMetric)),
                ], columns: 1))
                add(UI.pair(UI.card(review), chart("年度趋势", [yearMetric], compact: true), minimumWidth: 636))
            }
        } else {
            add(UI.empty("该年度暂无这项统计"))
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
                UI.row([UI.label("对比对象", .emphasis), control, UI.space(), UI.label("分界日期", .emphasis), picker]),
            ]))
        let days = report.days.values.sorted { $0.date < $1.date }
        let split = Calendar.current.startOfDay(for: comparison)
        let before = days.filter { $0.date < split }
        let after = days.filter { $0.date >= split }
        let prefs = recorder.preferences
        let names = value == 0 ? report.groups.keys.filter { prefs.isAI($0) } : [apps[value - 1]]
        let selected = report.days.mapValues { day -> Values in
            let groups = day.groups
            var totals = Values()
            for metric in [Metric.foreground, .write] where groups.values.contains(where: { $0.stats[metric] != nil }) {
                totals[metric] = names.reduce(0) { $0 + (groups[$1]?.stats.n(metric) ?? 0) }
            }
            return totals
        }
        let fields: [(String, Metric, Bool)] = [
            ("工具前台时间", .foreground, true), ("工具写入", .write, true), ("键盘次数", .keys, false), ("活跃时间", .active, false),
            ("整机写入", .write, false), ("内存换出", .swapOut, false),
        ]
        if detail != .comparison {
            if !before.isEmpty && !after.isEmpty {
                let legend = UI.row([
                    UI.icon("circle.fill", 8), UI.label("之前 · \(before.count) 天", .caption),
                    UI.icon("circle.fill", 8, color: .systemTeal), UI.label("当日及之后 · \(after.count) 天", .caption),
                ])
                var rows = [UI.title("日均变化", help: "每行上方为分界日前、下方为当日及之后，以两段日均值中的较大值为满格。", trailing: legend)]
                for (title, key, isApp) in fields {
                    func mean(_ group: [Frame]) -> Double? {
                        let values = group.compactMap { day in isApp ? selected[day.date]?[key] : day.stats[key] }
                        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
                    }
                    let a = mean(before), b = mean(after)
                    if a == nil && b == nil { continue }
                    if rows.count > 1 { rows.append(UI.divider()) }
                    rows.append(UI.comparisonRow(title, metric: key, before: a, after: b))
                }
                if rows.count == 1 { rows.append(UI.label("缺少可对比的指标", .secondary)) }
                rows.append(UI.row([UI.space(), detailLink(.comparison)]))
                add(UI.card(rows))
            } else {
                let missing = days.isEmpty ? "这段时间暂无记录" : before.isEmpty ? "分界日前暂无记录" : "分界日及之后暂无记录"
                var action: NSButton?
                if days.count > 1 {
                    let midpoint = days[days.count / 2].date
                    action = ActionButton("按记录中点分界") { [weak self] in
                        self?.comparison = midpoint
                        self?.render()
                    }
                } else if period != .all {
                    action = ActionButton("查看全部历史") { [weak self] in self?.select(.all) }
                }
                add(UI.empty(missing, icon: "calendar", action: action))
                if !days.isEmpty {
                    let totals = selected.values.reduce(into: Values()) { $0.merge($1) }
                    var data = [UI.title(control.titleOfSelectedItem ?? "工具活动", trailing: detailLink(.comparison))]
                    if totals[.foreground] != nil { data.append(UI.line("前台时间", totals.text(.foreground))) }
                    if totals[.write] != nil { data.append(UI.line("写入", totals.text(.write))) }
                    add(UI.card(data))
                }
            }
            return
        }
        let daily = days.reversed().map { day in
            let id = String(day.date.timeIntervalSince1970)
            let app = selected[day.date] ?? Values()
            let foreground = app.text(.foreground)
            let write = app.text(.write)
            return DiaryTable.Row(
                id,
                [
                    Fmt.date(day.date, "yyyy/MM/dd"), foreground, write, day.stats.text(.write), day.stats.text(.keys),
                    day.stats.text(.swapOut),
                ],
                [
                    app.n(.foreground), app.n(.write), day.stats.n(.write), day.stats.n(.keys),
                    day.stats.n(.swapOut),
                ])
        }
        add(
            UI.card([
                UI.title("逐日对照"),
                DiaryTable(["日期", "工具时间", "工具写入", "整机写入", "按键", "换出"], rows: daily, height: 238, barColumn: 1) { [weak self] id in
                    if let seconds = Double(id) { self?.review(at: Date(timeIntervalSince1970: seconds)) }
                },
            ]))
        let simultaneous = report.total.loadByForegroundApp ?? [:]
        let table = simultaneous.sorted { $0.value.n(.memoryPeak) > $1.value.n(.memoryPeak) }.map { name, v in
            DiaryTable.Row(
                name, [name, v.text(.memoryPeak), v.text(.active), v.text(.write), v.text(.swapOut)],
                [v.n(.memoryPeak), v.n(.active), v.n(.write), v.n(.swapOut)])
        }
        guard !table.isEmpty else { return }
        add(
            UI.card([
                UI.title("应用在前台时的整机负载"), DiaryTable(["应用", "内存峰值", "压力偏高", "同期写入", "换出"], rows: table, height: 235, barColumn: 1),
            ]))
    }
}
