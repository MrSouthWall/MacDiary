import AppKit

enum AppColumns: Int, CaseIterable {
    case usage, storage, resources, all

    var title: String { ["使用", "读写", "资源", "全部"][rawValue] }
    var metrics: [Metric] {
        switch self {
        case .usage: return [.foreground, .active, .launches]
        case .storage: return [.read, .write]
        case .resources: return [.cpu, .memoryPeak, .down, .up]
        case .all: return Self.usage.metrics + Self.storage.metrics + Self.resources.metrics
        }
    }
}

extension Dashboard {
    func disks() {
        let total = report.total
        let drives = total.drives.values.sorted { $0.name < $1.name }
        if drives.isEmpty && total.stats[.read] == nil && total.stats[.write] == nil {
            add(UI.empty("暂无硬盘读写记录", icon: "externaldrive"))
            processTable(.write)
            return
        }
        let index = driveID.flatMap { id in drives.firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0
        let selected = index == 0 ? nil : drives[index - 1]
        let picker = Choice(["整机"] + drives.map { $0.name + " · " + $0.bsd }, index: index) { [weak self] i in
            self?.driveID = i == 0 ? nil : drives[i - 1].id
            self?.trendMetric = nil
            self?.render(top: true)
        }
        picker.setAccessibilityLabel("选择硬盘")
        picker.widthAnchor.constraint(lessThanOrEqualToConstant: 360).isActive = true
        let key = selected?.id
        func extract(_ frame: Frame) -> Values {
            if let key { return frame.drives[key]?.stats ?? Values() }
            return frame.stats
        }
        let s = extract(total)
        let days = report.days.values.map(extract).filter { $0[.read] != nil || $0[.write] != nil }
        if selected != nil {
            add(UI.row([backButton("整机"), picker, UI.space()]))
        } else if !drives.isEmpty {
            add(UI.row([picker, UI.space()]))
        }
        if s[.read] != nil || s[.write] != nil {
            add(transferSummary(s, .read, .write, symbol: "externaldrive", title: "读写总量"))
        }
        if selected == nil { driveList(compact: false) }
        trendPicker([
            ("读写趋势", [.read, .write]), ("剩余寿命", [.health]), ("温度变化", [.temperature]),
            ("SMART 累计写入", [.lifeWrite]), ("读写服务时间", [.latency]),
            ("单次读写大小", [.readSize, .writeSize]), ("读写次数", [.readOps, .writeOps]), ("每秒操作数", [.iops]), ("读写总耗时", [.readTime, .writeTime]),
        ].filter { selected != nil || $0.1.first == .read }, values: s, get: extract)
        if days.count > 1 {
            let daily = [Metric.read, .write].compactMap { key -> NSView? in
                let values = days.compactMap { $0[key] }
                guard let peak = values.max() else { return nil }
                let average = values.reduce(0, +) / Double(values.count)
                return UI.row([UI.label(key.title, .emphasis).fixed(52),
                               UI.label("日均 " + Fmt.bytes(average), .amount).fixed(148),
                               ValueBar([(average, key == .read ? .systemBlue : .systemTeal)], maximum: peak),
                               UI.label("峰值 " + Fmt.bytes(peak), .amount).fixed(140)])
            }
            add(UI.card([UI.title("每日读写", help: "条形长度表示日均读写量与单日峰值之比。")] + daily))
        }
        if let drive = selected {
            let v = drive.stats
            let failed = drive.smart?.failure != nil
            let status = failed ? "SMART 未更新" : v.n(.warning) > 0 ? "SMART 警告"
                : v[.health] == nil ? "SMART 不可用" : "剩余寿命 " + v.text(.health)
            var content = [
                UI.title(
                    drive.name, symbol: "externaldrive",
                    help: "SMART 显示区间内最后一次读数。读写错误与重试为区间增量，服务时间按驱动累计耗时和操作次数估算。",
                    trailing: UI.label(
                        status, .heading, color: failed || v.n(.warning) > 0 ? .systemOrange : v[.health] == nil ? .secondaryLabelColor : .systemBlue))
            ]
            var identity = [drive.link, drive.bsd]
            if v[.capacity] != nil { identity.append(v.text(.capacity)) }
            if !drive.firmware.isEmpty { identity.append("固件 " + drive.firmware) }
            content.append(UI.label(identity.joined(separator: " · "), .secondary))
            if let smart = drive.smart {
                content.append(UI.wrapping(smart.summary, .secondary))
                if failed && v[.health] != nil {
                    content.append(UI.wrapping("以下 SMART 指标为所选区间内最后一次成功的读数。", .secondary))
                }
            }
            let keys: [Metric] = [
                .temperature, .warning, .lifeRead, .lifeWrite, .hours, .cycles, .unsafe, .mediaErrors, .errorLog,
                .spare, .spareLimit, .wear, .hostReads, .hostWrites, .busyMinutes, .warmMinutes, .hotMinutes,
                .latency, .errors, .retries,
            ]
            let available = keys.filter { v[$0] != nil }
            if !available.isEmpty {
                content.append(UI.divider())
                content.append(UI.details(available.map { ($0 == .cycles ? "通电次数" : $0.title, v.text($0)) }))
            }
            let operations: [Metric] = [.readOps, .writeOps, .readSize, .writeSize, .readTime, .writeTime, .readDelay, .writeDelay,
                                        .readErrors, .writeErrors, .readRetries, .writeRetries, .iops]
            let io = operations.compactMap { metric in v[metric].map { (metric.title, metric.format($0)) } }
            if !io.isEmpty {
                content += [UI.divider(), UI.title("读写明细", help: "平均服务时间按操作次数加权，每秒操作数按实测时长加权。仅汇总有对应计数器的区间。"), UI.details(io)]
            }
            if let budget = recorder.preferences.budgets[drive.id] {
                content.append(
                    UI.line(
                        "写入预算 · 日 / 周 / 月",
                        [budget.daily, budget.weekly, budget.monthly].map { $0 > 0 ? Fmt.number($0) + " GB" : "关" }
                            .joined(separator: " / ")))
            }
            if machine == recorder.machine {
                let edit = UI.link("设置写入预算") { [weak self] in
                    self?.budgetID = drive.id
                    self?.showSettings(.rules)
                }
                content.append(UI.row([edit, UI.space()]))
            }
            add(UI.card(content))
            let snapshots = report.rows.filter { $0.drives[drive.id]?.stats[.health] != nil }
            if let first = snapshots.first, let last = snapshots.last {
                let a = extract(first)
                let b = extract(last)
                let days = last.date.timeIntervalSince(first.date) / 86400
                let wear = a.n(.health) - b.n(.health)
                var readings = [("区间开始", a.text(.health)), ("区间结束", b.text(.health))]
                if days >= 30 && wear > 0 {
                    let months = days / wear * b.n(.health) / 30.44
                    readings += [("健康度下降", "\(Fmt.number(wear)) 个百分点"), ("标称耐久度预计剩余", "约 \(Fmt.number(months)) 个月")]
                }
                add(UI.card([
                    UI.title("耐久度变化", help: "记录满 30 天且健康度下降后，按消耗速率线性估算标称耐久度。估算值无法预测故障时间。"),
                    UI.details(readings),
                ]))
            }
        } else {
            processTable(.write)
        }
    }

    func driveList(compact: Bool) {
        let drives = report.total.drives.values.sorted {
            if ($0.stats.n(.warning) > 0) != ($1.stats.n(.warning) > 0) { return $0.stats.n(.warning) > 0 }
            return $0.name < $1.name
        }
        guard !drives.isEmpty else { return }
        var content = [UI.title(compact ? "硬盘健康" : "实体硬盘", symbol: "externaldrive",
                                trailing: compact ? UI.link("全部硬盘") { [weak self] in self?.navigate(.disks) } : nil)]
        for drive in drives.prefix(compact ? 2 : drives.count) {
            let v = drive.stats
            let warning = v.n(.warning) > 0
            let color: NSColor = warning ? .systemOrange : .systemTeal
            if content.count > 1 { content.append(UI.divider()) }
            let name = UI.label(drive.name, .heading)
            name.toolTip = drive.name
            let button = UI.link("详情") { [weak self] in
                guard let self else { return }
                if compact {
                    self.navigate(.disks)
                    self.driveID = drive.id
                } else {
                    self.parentOffset = self.scroll.contentView.bounds.origin
                    self.driveID = drive.id
                    self.trendMetric = nil
                    self.render(top: true)
                }
            }
            button.setAccessibilityLabel(drive.name + "详情")
            var row: [NSView] = [name, UI.label(drive.link, .secondary), UI.space()]
            if drive.smart?.failure == nil, v[.temperature] != nil {
                row.append(UI.row([UI.icon("thermometer", 14, color: v.n(.temperature) >= 70 ? .systemOrange : .secondaryLabelColor),
                                   UI.label(v.text(.temperature), .amount)], gap: UI.Space.tight))
            }
            if warning { row.append(UI.label("SMART 警告", .emphasis, color: color)) }
            if let failure = drive.smart?.failure {
                let label = UI.label(failure == "SMART 不支持" ? failure : "SMART 未更新", .caption,
                                     color: drive.smart?.succeeded != nil ? .systemOrange : .secondaryLabelColor)
                label.toolTip = drive.smart?.summary
                row.append(label)
            } else if let health = RatioRing.share(v[.health], of: 100) {
                let bar = ValueBar([(health, color)], maximum: 1).fixed(92)
                bar.toolTip = "剩余健康度 " + v.text(.health)
                row.append(UI.row([bar, UI.label(v.text(.health), .amount)]))
            } else if !warning {
                row.append(UI.label("SMART 不可用", .caption))
            }
            content.append(UI.row(row + [button], gap: UI.Space.row))
        }
        add(UI.card(content))
    }

    func processTable(_ sort: Metric) {
        if let card = ranking(sort, limit: 5) { add(card) }
    }

    func ranking(_ metric: Metric, limit: Int) -> NSView? {
        let apps = report.groups.values.filter { $0.stats.n(metric) > 0 }.sorted {
            let a = $0.stats.n(metric), b = $1.stats.n(metric)
            return a == b ? $0.name < $1.name : a > b
        }.prefix(limit)
        guard let leader = apps.first else { return nil }
        let all = UI.link("全部应用") { [weak self] in self?.openApps(sortedBy: metric) }
        let title = section == .disks ? "整机应用 · " : "应用排行 · "
        var views = [UI.title(title + metric.title, trailing: all)]
        let valueWidth = apps.reduce(CGFloat(76)) { width, app in
            let value = app.stats.text(metric) as NSString
            return max(width, ceil(value.size(withAttributes: [.font: UI.Style.amount.font]).width) + 4)
        }
        for app in apps {
            let name = ActionButton(app.name) { [weak self] in self?.openApps(sortedBy: metric, name: app.name) }
            name.isBordered = false
            name.alignment = .left
            name.contentTintColor = .linkColor
            name.font = UI.Style.emphasis.font
            name.lineBreakMode = .byTruncatingTail
            name.toolTip = "查看 " + app.name
            name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let bar = ValueBar([(app.stats.n(metric), .systemBlue)], maximum: leader.stats.n(metric))
            if apps.count == 1 {
                views.append(UI.row([name, UI.space()]))
                views.append(UI.number(metric.title, app.stats.text(metric)))
                views.append(bar)
                continue
            }
            let amount = UI.label(app.stats.text(metric), .amount)
            amount.alignment = .right
            amount.toolTip = app.stats.text(metric)
            if apps.count == 2 {
                let caption = UI.row([name, UI.space(), amount])
                views.append(UI.column([caption, bar], gap: UI.Space.small))
                continue
            }
            let row = UI.row([name, bar, amount]).fixed(nil, 24)
            name.widthAnchor.constraint(equalTo: row.widthAnchor, multiplier: 0.31).isActive = true
            amount.fixed(min(128, valueWidth))
            views.append(row)
        }
        return UI.card(views, gap: apps.count <= 2 ? UI.Space.row : UI.Space.small, balanceRows: true)
    }

    private func openApps(sortedBy metric: Metric, name: String? = nil) {
        pendingAppName = name
        if section == .year {
            let interval = range
            visit(.apps, from: interval.start, to: min(Date(), interval.end.addingTimeInterval(-1)))
        } else {
            navigate(.apps)
        }
        if metric != .foreground { showSystem = true }
        appSort = metric
        appColumns = AppColumns.allCases.first { $0.metrics.contains(metric) } ?? .usage
    }

    func applications() {
        if detail == .folder {
            folderPanel()
            return
        }
        if let name = appName {
            if let app = report.groups[name] {
                applicationDetail(app)
            } else {
                add(UI.empty(name + " 在这段时间暂无记录", icon: "calendar", action: backButton("应用列表")))
            }
            return
        }
        let columns = NSSegmentedControl(labels: AppColumns.allCases.map(\.title), trackingMode: .selectOne,
                                         target: self, action: #selector(selectColumns(_:)))
        columns.selectedSegment = appColumns.rawValue
        columns.setAccessibilityLabel("显示指标")
        let sorts = appColumns.metrics
        let choice = Choice(sorts.map(\.title), index: sorts.firstIndex(of: appSort) ?? 0) { [weak self] i in
            self?.appSort = sorts[i]
            self?.render()
        }
        let toggle = Toggle("显示后台进程", showSystem) { [weak self] on in
            self?.showSystem = on
            self?.render()
        }
        let search = NSSearchField()
        search.placeholderString = "搜索应用或进程"
        search.stringValue = appFilter
        search.target = self
        search.action = #selector(searchApp(_:))
        search.sendsSearchStringImmediately = false
        search.sendsWholeSearchString = true
        search.fixed(185)
        let all = report.groups.values
        let apps = all.filter { app in
            (showSystem || !app.system) && (appFilter.isEmpty || app.name.localizedCaseInsensitiveContains(appFilter))
        }.sorted {
            if $0.stats.n(appSort) != $1.stats.n(appSort) { return $0.stats.n(appSort) > $1.stats.n(appSort) }
            if $0.stats.n(.write) != $1.stats.n(.write) { return $0.stats.n(.write) > $1.stats.n(.write) }
            return $0.name < $1.name
        }
        let bytes = all.reduce(0.0) { $0 + $1.stats.n(.write) }
        var headers = ["名称"] + sorts.map(\.title)
        let shareIndex = sorts.firstIndex(of: .write).map { $0 + 1 }
        if let shareIndex { headers.insert("写入占比", at: shareIndex + 1) }
        let rows = apps.map { app -> DiaryTable.Row in
            let stats = app.stats
            var fields = sorts.map(stats.text)
            var numbers = sorts.map(stats.n)
            if let shareIndex {
                let share = bytes > 0 ? stats.n(.write) * 100 / bytes : 0
                fields.insert(bytes > 0 ? Metric.cpu.format(share) : "—", at: shareIndex)
                numbers.insert(share, at: shareIndex)
            }
            return DiaryTable.Row(app.name, [app.name] + fields, numbers)
        }
        let barColumn = headers.firstIndex(of: appSort.title)
        let table = DiaryTable(headers, rows: rows, height: 422, barColumn: barColumn) { [weak self] name in
            self?.showApplication(name)
        }
        let count = UI.label("\(rows.count) 个应用与进程", .secondary)
        let hint = !showSystem && !all.isEmpty ? "只记录到后台活动，可勾选「显示后台进程」" : "暂无应用活动"
        let empty = UI.label(appFilter.isEmpty ? hint : "未找到匹配的应用或进程", .secondary)
        if appSort.rule == .sum {
            let active = apps.filter { $0.stats.n(appSort) > 0 }
            var shares = active.prefix(3).map { ($0.name, $0.stats.n(appSort), $0.stats.text(appSort)) }
            let rest = active.dropFirst(3).reduce(0.0) { $0 + $1.stats.n(appSort) }
            if rest > 0 { shares.append(("其他", rest, appSort.format(rest))) }
            if !shares.isEmpty {
                add(UI.card([UI.title(appSort.title + "分布", symbol: "chart.bar.fill"),
                             UI.distribution(shares, height: 16, stacked: true)]))
            }
        }
        var filters: [NSView] = [search, toggle, UI.space(), count]
        if machine == recorder.machine { filters.append(detailLink(.folder)) }
        add(UI.card([
            UI.row(filters, gap: UI.Space.row),
            UI.row([columns, UI.space(), UI.label("排序", .secondary), choice]),
            rows.isEmpty ? empty : table,
        ]))
    }
    @objc private func selectColumns(_ control: NSSegmentedControl) {
        guard let group = AppColumns(rawValue: control.selectedSegment) else { return }
        appColumns = group
        if !group.metrics.contains(appSort) { appSort = group == .storage ? .write : group.metrics[0] }
        render()
    }
    @objc private func searchApp(_ field: NSSearchField) {
        appFilter = field.stringValue
        render()
    }
    private func applicationDetail(_ app: AppUsage) {
        let v = app.stats
        let back = backButton("应用列表")
        add(UI.row([back, UI.label(app.name, .title), UI.space()]))
        add(
            UI.grid(
                [
                    ("前台时间", v.text(.foreground), "clock"), ("活跃时间", v.text(.active), "bolt"),
                    ("启动次数", v.text(.launches), "play.circle"), ("切入前台", v.text(.switches), "arrow.up.right.square"),
                    ("读取", v.text(.read), "arrow.down.circle"),
                    ("写入", v.text(.write), "arrow.up.circle"), ("内存峰值", v.text(.memoryPeak), "memorychip"),
                ], tinted: true))
        func get(_ row: Frame) -> Values { row.groups[app.name]?.stats ?? Values() }
        trendPicker([
            ("前台与活跃", [.foreground, .active]), ("应用读写", [.read, .write]), ("CPU 占用", [.cpu]),
            ("内存占用", [.memory]), ("应用流量", [.down, .up]),
        ], values: v, get: get)
        let related = report.total.apps.values.filter { $0.name == app.name }.sorted {
            $0.stats.n(.write) > $1.stats.n(.write)
        }
        let metrics: [Metric] = [.read, .write, .cpu, .memoryPeak]
        let rows = related.map { item in
            DiaryTable.Row(item.process, [item.process] + metrics.map(item.stats.text), metrics.map(item.stats.n))
        }
        if !rows.isEmpty {
            add(UI.card([UI.title("相关进程"), DiaryTable(["进程"] + metrics.map(\.title), rows: rows, height: 244, barColumn: 2)]))
        }
    }
}
