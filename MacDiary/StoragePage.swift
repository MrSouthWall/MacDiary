import AppKit

extension Dashboard {
    func disks() {
        let total = report.total
        let drives = total.drives.values.sorted { $0.name < $1.name }
        let index = driveID.flatMap { id in drives.firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0
        let selected = index == 0 ? nil : drives[index - 1]
        let picker = Choice(["整机"] + drives.map { $0.name + " · " + $0.bsd }, index: index) { [weak self] i in
            self?.driveID = i == 0 ? nil : drives[i - 1].id
            self?.render()
        }
        let key = selected?.id
        func extract(_ frame: Frame) -> Values {
            if let key { return frame.drives[key]?.stats ?? Values() }
            return frame.stats
        }
        let s = extract(total)
        let days = report.days.values.map(extract).filter { $0[.read] != nil || $0[.write] != nil }
        func average(_ metric: Metric) -> String { days.isEmpty ? "—" : Fmt.bytes(s.n(metric) / Double(days.count)) }
        add(
            UI.row([
                picker, UI.space(),
                ActionButton("健康报告", icon: "square.and.arrow.up") { [weak self] in self?.export(index: 3) },
            ]))
        add(
            UI.grid(
                [
                    ("区间读取", s.text(.read), "arrow.down.circle"), ("区间写入", s.text(.write), "arrow.up.circle"),
                    ("日写入峰值", Metric.write.format(days.compactMap { $0[.write] }.max()), "chart.bar"),
                    ("日均读取", average(.read), "calendar"), ("日均写入", average(.write), "calendar"),
                    ("日读取峰值", Metric.read.format(days.compactMap { $0[.read] }.max()), "chart.bar"),
                ], tinted: true))
        add(chart("读写趋势", [.read, .write], unitControl: true, get: extract))
        if let drive = selected {
            let v = drive.stats
            let status = v[.health] == nil ? "SMART 不可用" : v.n(.warning) > 0 ? "SMART 警告" : "剩余寿命 " + v.text(.health)
            var content = [
                UI.title(
                    drive.name, symbol: "externaldrive",
                    trailing: UI.label(
                        status, weight: .semibold, color: v.n(.warning) > 0 ? .systemOrange : .systemBlue))
            ]
            content.append(
                UI.note(drive.link + " · " + drive.bsd + " · " + v.text(.capacity) + " · 固件 " + drive.firmware))
            let keys: [Metric] = [
                .temperature, .warning, .lifeRead, .lifeWrite, .hours, .cycles, .unsafe, .mediaErrors, .errorLog,
                .spare, .spareLimit, .latency, .errors, .retries, .warmMinutes, .hotMinutes,
            ]
            content.append(UI.divider())
            content.append(UI.details(keys.map { ($0 == .cycles ? "通电次数" : $0.title, v.text($0)) }))
            content.append(UI.note("SMART 为区间内最后一次可用读数。读写错误与重试为区间增量，服务时间按驱动累计耗时和操作次数估算。"))
            if let budget = recorder.preferences.budgets[drive.id] {
                content.append(
                    UI.line(
                        "写入预算 · 日 / 周 / 月",
                        [budget.daily, budget.weekly, budget.monthly].map { $0 > 0 ? Fmt.number($0) + " GB" : "关" }
                            .joined(separator: " / ")))
            }
            content.append(UI.row([jump("设置写入预算", .settings), UI.space()]))
            add(UI.card(content))
            let snapshots = report.rows.filter { $0.drives[drive.id]?.stats[.health] != nil }
            if let first = snapshots.first, let last = snapshots.last {
                let a = extract(first)
                let b = extract(last)
                let days = last.date.timeIntervalSince(first.date) / 86400
                let wear = a.n(.health) - b.n(.health)
                let explanation: String
                if days >= 30 && wear > 0 {
                    let months = days / wear * b.n(.health) / 30.44
                    explanation =
                        "约 \(Fmt.number(days)) 天内下降 \(Fmt.number(wear)) 个百分点。按此速率线性估算，约 \(Fmt.number(months)) 个月用完标称耐久度。此值无法预测故障时间。"
                } else {
                    explanation = "至少记录 30 天并观察到健康度下降后，才估算耐久度消耗时间。"
                }
                add(
                    UI.card([
                        UI.title("耐久度变化"), UI.details([("区间开始", a.text(.health)), ("区间结束", b.text(.health))]),
                        UI.note(explanation),
                    ]))
                add(chart("剩余寿命", [.health], get: extract))
                add(chart("温度变化", [.temperature], get: extract))
                add(chart("SMART 累计写入", [.lifeWrite], get: extract))
            }
            add(chart("读写服务时间", [.latency], get: extract))
        } else if drives.isEmpty {
            add(UI.empty("没有实体盘采样。导入的整机历史无法分摊到单块硬盘。", icon: "externaldrive"))
        } else {
            var sections = [UI.title("实体硬盘", symbol: "externaldrive")]
            for drive in drives {
                if sections.count > 1 { sections.append(UI.divider()) }
                let v = drive.stats
                let details = ActionButton("详情", icon: "chevron.right") { [weak self] in
                    self?.driveID = drive.id
                    self?.render(top: true)
                }
                let status = UI.label(
                    v.text(.health), size: 17, weight: .semibold, color: v.n(.warning) > 0 ? .systemOrange : .systemBlue
                )
                sections.append(
                    UI.row([
                        UI.label(drive.name, size: 14, weight: .semibold),
                        UI.label(drive.link, size: 12, color: .secondaryLabelColor), UI.space(),
                        UI.label(v.text(.temperature), weight: .medium), status, details,
                    ]))
                sections.append(
                    UI.details([
                        ("区间读取", v.text(.read)), ("区间写入", v.text(.write)), ("累计读取", v.text(.lifeRead)),
                        ("累计写入", v.text(.lifeWrite)),
                    ]))
            }
            add(UI.card(sections))
        }
        add(UI.note("日均值按有读写采样的日期计算。实体盘使用驱动增量，SMART 累计值从硬盘出厂起算。进程读写覆盖整机，不能精确归属到单块盘。"))
        processTable(.write)
    }

    func processTable(_ sort: Metric) {
        let groups = report.groups.values.filter { $0.stats.n(sort) > 0 }.sorted { $0.stats.n(sort) > $1.stats.n(sort) }
        if groups.isEmpty {
            add(UI.note("暂无可用的应用级数据。应用日记和对应资源模块需同时启用。"))
            return
        }
        let metrics: [Metric] = sort == .down ? [.down, .up] : (sort == .write ? [.write, .read] : [sort, .write])
        let rows = groups.map { app in
            DiaryTable.Row(app.name, [app.name] + metrics.map(app.stats.text), metrics.map(app.stats.n))
        }
        let table = DiaryTable(["应用或进程"] + metrics.map(\.title), rows: rows, height: 254) { [weak self] name in
            self?.navigate(.apps)
            self?.appName = name
        }
        add(UI.card([UI.title("应用排行 · " + sort.title), table]))
    }

    func applications() {
        if let name = appName, let app = report.groups[name] {
            applicationDetail(app)
            return
        }
        let sorts: [Metric] = [.foreground, .active, .launches, .write, .read, .cpu, .memoryPeak, .down, .up]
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
        let rows = apps.map { app -> DiaryTable.Row in
            let v = app.stats
            let portion = bytes > 0 ? v.n(.write) * 100 / bytes : 0
            let metrics: [Metric] = [.foreground, .active, .launches, .read, .write]
            let fields = [app.name] + metrics.map(v.text) + [bytes > 0 ? Metric.cpu.format(portion) : "—"]
            return DiaryTable.Row(
                app.name, fields + [.cpu, .memoryPeak, .down, .up].map(v.text),
                metrics.map(v.n) + [portion, v.n(.cpu), v.n(.memoryPeak), v.n(.down), v.n(.up)])
        }
        let table = DiaryTable(
            ["名称", "前台时间", "活跃时间", "启动次数", "读取", "写入", "写入占比", "CPU", "内存峰值", "下载", "上传"], rows: rows, height: 422
        ) { [weak self] name in
            self?.appName = name
            self?.render(top: true)
        }
        add(
            UI.card([
                UI.row([search, toggle, UI.space(), UI.label("排序", color: .secondaryLabelColor), choice]), table,
                UI.note("共 \(rows.count) 个应用或进程。点按一行查看历史和相关进程。写入占比以记录到的进程写入总量为分母。"),
            ]))
        add(UI.note("实时数据按进程父子关系归组，系统历史按 PowerLog 进程组估算。短时进程、未授权的系统进程可能遗漏。单个进程使用多个核心时 CPU 可超过 100%。"))
        folderPanel()
    }
    @objc private func searchApp(_ field: NSSearchField) {
        appFilter = field.stringValue
        render()
    }
    private func applicationDetail(_ app: AppUsage) {
        let v = app.stats
        let back = ActionButton("应用列表", icon: "chevron.left") { [weak self] in
            self?.appName = nil
            self?.render(top: true)
        }
        add(UI.row([back, UI.label(app.name, size: 18, weight: .semibold), UI.space()]))
        add(
            UI.grid(
                [
                    ("前台时间", v.text(.foreground), "clock"), ("活跃时间", v.text(.active), "bolt"),
                    ("启动次数", v.text(.launches), "play.circle"), ("读取", v.text(.read), "arrow.down.circle"),
                    ("写入", v.text(.write), "arrow.up.circle"), ("内存峰值", v.text(.memoryPeak), "memorychip"),
                ], tinted: true))
        let selected = report.rows.filter { $0.apps.values.contains { $0.name == app.name } }
        func get(_ row: Frame) -> Values { row.groups[app.name]?.stats ?? Values() }
        add(chart("应用读写", [.read, .write], source: selected, unitControl: true, get: get))
        let related = report.total.apps.values.filter { $0.name == app.name }.sorted {
            $0.stats.n(.write) > $1.stats.n(.write)
        }
        let metrics: [Metric] = [.read, .write, .cpu, .memoryPeak]
        let rows = related.map { item in
            DiaryTable.Row(item.process, [item.process] + metrics.map(item.stats.text), metrics.map(item.stats.n))
        }
        add(UI.card([UI.title("相关进程"), DiaryTable(["进程"] + metrics.map(\.title), rows: rows, height: 244)]))
        for (title, keys) in [
            ("前台与活跃", [Metric.foreground, .active]), ("CPU 占用", [.cpu]), ("内存占用", [.memory]), ("应用流量", [.up, .down]),
        ] where keys.contains(where: { v[$0] != nil }) {
            add(chart(title, keys, source: selected, get: get))
        }
    }
}
