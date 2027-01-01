import AppKit

final class Dashboard: NSViewController {
    enum Detail: String {
        case keys = "键位明细"
        case sensors = "温度与风扇"
        case swap = "内存交换"
        case charging = "充电记录"
        case folder = "文件夹活动"
        case devices = "当前雷雳设备"
        case comparison = "对照明细"
        case rules = "分析与写入预算"
        case data = "数据管理"
    }
    let recorder: Recorder
    let scroll = NSScrollView()
    let page = FlippedView()
    let stack = UI.column([], gap: UI.Space.section)
    private(set) var section: Section = .overview
    private(set) var period: Period = .today
    var from = Date()
    var to = Date()
    var year = Date()
    var comparison = Calendar.current.date(byAdding: .day, value: -7, to: Date())!
    var machine: String?
    var machines: [String: String] = [:]
    var report = Report([])
    var navigate: (Section) -> Void = { _ in }
    var periodChanged: () -> Void = {}
    var driveID: String?
    var appName: String?
    var pendingAppName: String?
    var showSystem = false
    var appSort = Metric.foreground
    var appColumns = AppColumns.usage
    var appFilter = ""
    var yearMetric = Metric.active
    var compareApp: String?
    var replayDate: Date?
    var replayIndex: Int?
    var player: ReplayPlayer?
    var trendUnit = 0
    var trendMetric: Metric?
    var interfaceErrors = false
    var eventFilter = 0
    var activityOffset = 0
    static let activityPageSize = 200
    private(set) var detail: Detail?
    var parentOffset: NSPoint?
    var customising = false
    var trace: FolderTrace?
    var budgetFields = [NSTextField]()
    var budgetID: String?
    weak var samplingStatus: NSStackView?
    var settingsStart = Date()
    var settingsEnd = Date()
    var errorText: String?
    private var request: Recorder.ReadRequest?
    var replayRequest: Recorder.ReadRequest?
    private var resetScroll = true
    private var lastFetched = Date.distantPast
    private var lastKeyboardStatus: [Bool] = []
    private var lastKeyboardSample: Date?
    private var lastKeyboardRange: DateInterval?
    private var lastKeyboardFailure: String?
    // Leave the SwiftUI keyboard and its layers in the hierarchy across
    // background samples, date changes and application filters.
    var mountedKeyboard: NSView? {
        guard section == .keyboard, detail == nil, let pane = recorder.keyboard.pane,
              pane.mode == recorder.keyboard.mode, let card = pane.card,
              stack.arrangedSubviews.contains(where: { $0 === card }) else { return nil }
        return card
    }
    private var keyboardStatus: [Bool] {
        [recorder.paused, recorder.keyboardAvailable, recorder.preferences.enabled.contains(.keyboard)]
    }
    var showsReport: Bool {
        if section == .keyboard { return recorder.keyboard.hasDateFilter }
        return section != .settings && detail != .folder && detail != .devices && !customising
    }
    var range: DateInterval {
        if section == .year { return Calendar.current.dateInterval(of: .year, for: year)! }
        return period.interval(from: from, to: to)
    }
    init(recorder: Recorder) {
        self.recorder = recorder
        machine = recorder.machine
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func loadView() {
        view = NSView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = UI.canvas
        scroll.automaticallyAdjustsContentInsets = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        // The unified toolbar can leave the space between its controls clear.
        // Keep AppKit's titlebar material over just the scrolling content behind it.
        let backdrop = NSVisualEffectView()
        backdrop.material = .titlebar
        backdrop.blendingMode = .withinWindow
        backdrop.state = .active
        let separator = UI.divider()
        for child in [backdrop, separator] {
            child.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(child)
        }
        scroll.documentView = page
        page.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            backdrop.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            backdrop.topAnchor.constraint(equalTo: view.topAnchor),
            backdrop.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            separator.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor),
            page.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            page.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            page.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.topAnchor.constraint(equalTo: page.topAnchor, constant: UI.Space.page),
            stack.bottomAnchor.constraint(equalTo: page.bottomAnchor, constant: -UI.Space.page),
            stack.leadingAnchor.constraint(equalTo: page.leadingAnchor, constant: UI.Space.page),
            stack.trailingAnchor.constraint(equalTo: page.trailingAnchor, constant: -UI.Space.page),
        ])
    }
    func show(_ section: Section) {
        _ = view
        if self.section == .keyboard, section != .keyboard { recorder.keyboard.suspend() }
        self.section = section
        appName = section == .apps ? pendingAppName : nil
        pendingAppName = nil
        appFilter = ""
        trendUnit = 0
        trendMetric = nil
        driveID = nil
        customising = false
        detail = nil
        parentOffset = nil
        eventFilter = 0
        interfaceErrors = false
        activityOffset = 0
        replayIndex = nil
        if section != .replay { replayDate = nil }
        if section != .apps {
            trace?.stop()
            trace = nil
        }
        resetScroll = true
        reload()
    }
    func select(_ period: Period) {
        self.period = period
        activityOffset = 0
        parentOffset = nil
        replayIndex = nil
        replayDate = nil
        resetScroll = true
        trendUnit = 0
        periodChanged()
        reload()
    }
    func update() {
        if section == .keyboard, recorder.keyboard.adjustingPreferences, lastKeyboardStatus == keyboardStatus { return }
        if section == .keyboard && !recorder.keyboard.showsSummary {
            if recorder.keyboard.hasDateFilter { recorder.keyboard.store.selectRange(range) }
            if lastKeyboardStatus != keyboardStatus { render() }
            return
        }
        // Menu updates and other notifications can arrive many times between
        // samples. They need no view changes, even on the detail screen.
        if section == .keyboard, lastKeyboardStatus == keyboardStatus, lastKeyboardRange == range,
           lastKeyboardFailure == recorder.failure, errorText == nil,
           (recorder.keyboard.source == .history || lastKeyboardSample == recorder.latest?.date) { return }
        if section == .settings, detail == .data, request == nil,
            let status = samplingStatus, let frame = recorder.latest {
            populateSamplingStatus(status, frame: frame)
            return
        }
        guard request == nil, section != .settings, section != .replay, !customising, detail != .folder, trace == nil,
            !(view.window?.firstResponder is NSTextView), !scroll.contentView.inLiveResize
        else { return }
        if range.end <= Date() || (machine != nil && machine != recorder.machine) { return }
        if range.duration > 32 * 86400 && Date().timeIntervalSince(lastFetched) < 600 { return }
        if period != .today && Date().timeIntervalSince(lastFetched) < 4 { return }
        reload()
    }
    func suspend() {
        if section == .keyboard { recorder.keyboard.suspend() }
        request?.cancel()
        request = nil
        endReplay()
        trace?.stop()
        trace = nil
        report = Report([])
        for child in stack.arrangedSubviews { child.removeFromSuperview() }
    }
    private func endReplay() {
        replayRequest?.cancel()
        replayRequest = nil
        player?.pause()
        player?.onSelect = nil
        player = nil
    }
    func reload(afterSample: Bool = false) {
        request?.cancel()
        endReplay()
        // Live input and cinema need no report. Playback has its own local date query.
        if section == .keyboard, !recorder.keyboard.showsSummary {
            request = nil
            report = Report([])
            errorText = nil
            render()
            return
        }
        let machine = machine
        let selectedRange = range
        let section = section
        let selected = appName
        let keyboard = section == .keyboard ? recorder.keyboard : nil
        let source = keyboard?.source
        let history = keyboard?.store.database
        let local = recorder.machine
        let activity = section == .events && eventFilter == 3 ? activityOffset : nil
        let annualApps = section == .apps && selectedRange.duration > 32 * 86400
        let loading = "正在读取" + section.title + "…"
        let monthProgress = annualApps && resetScroll ? UI.label(loading, .secondary) : nil
        if selectedRange.duration > 32 * 86400 && trendUnit == 1 { trendUnit = 0 }
        let hourly = trendUnit == 1
        let lastSample = recorder.latest?.date
        request = recorder.read(purpose: afterSample ? .refresh : .display, { [weak monthProgress] store -> (Report, [String: String]) in
            let report: Report
            if let history, let source {
                report = try store.keyboardReport(selectedRange, machine: machine, local: local, source: source,
                                                  history: history, hourly: hourly)
            } else if let activity {
                var result = Report([])
                result.events = try store.events(selectedRange, machine: machine, limit: Dashboard.activityPageSize + 1,
                                                 activityOffset: activity)
                report = result
            } else if annualApps {
                report = try store.applicationReport(selectedRange, machine: machine, selected: selected) { date in
                    DispatchQueue.main.async {
                        guard let monthProgress, monthProgress.window != nil else { return }
                        monthProgress.stringValue = loading + "  已汇总至 " + Fmt.date(date, "yyyy 年 M 月")
                    }
                }
            } else {
                report = try store.report(selectedRange, machine: machine, section: section, hourly: hourly)
            }
            return (report, try store.computers())
        }) { [weak self] result in
            guard let self else { return }
            self.request = nil
            if keyboard?.loadingStatistics == true { keyboard?.loadingStatistics = false }
            switch result {
            case .success(let data):
                self.report = data.0
                self.machines = data.1
                self.errorText = nil
                if keyboard != nil {
                    self.lastKeyboardSample = lastSample
                    self.lastKeyboardRange = selectedRange
                    self.lastKeyboardFailure = self.recorder.failure
                }
            case .failure(let error):
                self.report = Report([])
                self.errorText = error.localizedDescription
            }
            self.lastFetched = Date()
            self.render()
            if self.period == .today, let latest = self.recorder.latest?.date, lastSample != latest,
                (self.report.rows.last?.date ?? .distantPast) < latest {
                self.update()
            }
        }
        if resetScroll {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self, weak request] in
                guard let self, let request, self.request === request else { return }
                if let keyboard {
                    keyboard.loadingStatistics = true
                    // Keep the previous result visible while reading a large
                    // range. On first entry mount a usable keyboard immediately.
                    if self.mountedKeyboard == nil && self.detail == nil {
                        self.report = Report([])
                        self.errorText = nil
                        self.render()
                    }
                    return
                }
                for child in self.stack.arrangedSubviews { child.removeFromSuperview() }
                let progress = NSProgressIndicator()
                progress.style = .spinning
                progress.controlSize = .small
                progress.startAnimation(nil)
                self.add(UI.row([progress, monthProgress ?? UI.label(loading, .secondary), UI.space()]))
                self.scroll.contentView.scroll(to: self.pageStart)
            }
        }
    }
    // With a full-height scroll view, the first screen starts above document zero.
    private var pageStart: NSPoint { NSPoint(x: 0, y: -scroll.contentInsets.top) }

    func render(top: Bool = false) {
        let offset = top || resetScroll ? pageStart : scroll.contentView.bounds.origin
        resetScroll = false
        trace?.stop()
        trace = nil
        endReplay()
        let keyboard = mountedKeyboard
        for view in stack.arrangedSubviews where view !== keyboard { view.removeFromSuperview() }
        func insert(_ child: NSView, at index: Int) {
            stack.insertArrangedSubview(child, at: index)
            child.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        insert(header(), at: 0)
        if let error = errorText ?? recorder.failure {
            insert(UI.empty("记录不可用 · " + error, icon: "exclamationmark.triangle"), at: 1)
        }
        switch section {
        case .overview: overview()
        case .apps: applications()
        case .disks: disks()
        case .keyboard:
            lastKeyboardStatus = keyboardStatus
            keyboardPage()
        case .mouse, .performance, .memory, .network, .battery: systemPage()
        case .events: events()
        case .replay: replay()
        case .year: annual()
        case .compare: compare()
        case .settings: settings()
        }
        if offset != pageStart || section == .keyboard { view.layoutSubtreeIfNeeded() }
        if scroll.contentView.bounds.origin != offset {
            scroll.contentView.scroll(to: offset)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }
    func add(_ child: NSView) { UI.append(child, to: stack) }
    func showApplication(_ name: String) {
        parentOffset = scroll.contentView.bounds.origin
        appName = name
        trendMetric = nil
        if range.duration > 32 * 86400 {
            resetScroll = true
            reload()
        } else {
            render(top: true)
        }
    }
    func openDetail(_ detail: Detail) {
        parentOffset = scroll.contentView.bounds.origin
        self.detail = detail
        periodChanged()
        render(top: true)
    }
    func showSettings(_ detail: Detail) {
        navigate(.settings)
        self.detail = detail
    }
    func detailLink(_ detail: Detail) -> NSButton {
        UI.link(detail.rawValue) { [weak self] in self?.openDetail(detail) }
    }
    func returnToParent() {
        detail = nil
        customising = false
        appName = nil
        trendMetric = nil
        if section == .disks { driveID = nil }
        periodChanged()
        render(top: true)
        if let parentOffset {
            if parentOffset != pageStart { view.layoutSubtreeIfNeeded() }
            scroll.contentView.scroll(to: parentOffset)
            scroll.reflectScrolledClipView(scroll.contentView)
            self.parentOffset = nil
        }
    }
    func backButton(_ title: String) -> NSButton {
        let back = ActionButton(title, icon: "chevron.left") { [weak self] in self?.returnToParent() }
        back.keyEquivalent = "["
        back.keyEquivalentModifierMask = .command
        back.setAccessibilityLabel("返回" + title)
        return back
    }
    func jump(_ title: String, _ section: Section) -> NSButton {
        ActionButton(title) { [weak self] in self?.navigate(section) }
    }
    private func header() -> NSView {
        let title: String
        if section == .overview {
            title = period == .today ? "今日概览" : (period == .custom ? "区间概览" : period.title + "概览")
        } else if section == .year {
            title = Fmt.date(year, "yyyy 年") + "度报告"
        } else {
            title = section.title
        }
        let heading = UI.label(customising ? "自定义概览" : detail?.rawValue ?? title, .page)
        let titleRow = UI.row([])
        if detail != nil { titleRow.addArrangedSubview(backButton(section.title)) }
        titleRow.addArrangedSubview(heading)
        if showsReport, let help = section.statisticsHelp { titleRow.addArrangedSubview(UI.info(help)) }
        titleRow.addArrangedSubview(UI.space())
        var headerViews: [NSView] = [titleRow]
        if section == .year {
            headerViews.append(UI.label("已记录 \(report.days.count) 天", .secondary))
        } else if showsReport {
            if period == .custom {
                let start = DayPicker(from) { [weak self] date in
                    self?.from = date
                    self?.select(.custom)
                }
                let end = DayPicker(to) { [weak self] date in
                    self?.to = date
                    self?.select(.custom)
                }
                start.setAccessibilityLabel("开始日期")
                end.setAccessibilityLabel("结束日期")
                headerViews.append(UI.row([start, UI.label("至", .secondary), end, UI.space()]))
            } else if section != .replay || (period != .today && period != .yesterday) {
                let first: Date?
                if section == .keyboard, period == .all {
                    first = recorder.keyboard.showsSummary
                        ? report.rows.first(where: { $0.hasKeyboardActivity })?.date
                        : recorder.keyboard.store.earliestRecord
                } else {
                    first = period == .all ? report.rows.first?.date ?? report.events.last?.date ?? Date() : range.start
                }
                let end = range.end.addingTimeInterval(-1)
                let dateText = first.map { start in
                    Calendar.current.isDate(start, inSameDayAs: end)
                        ? Fmt.date(start, "yyyy 年 M 月 d 日  EEEE")
                        : Fmt.date(start, "yyyy 年 M 月 d 日") + "  –  " + Fmt.date(end, "yyyy 年 M 月 d 日")
                } ?? "全部时间"
                headerViews.append(UI.label(dateText, .secondary))
            }
        }
        var children: [NSView] = [UI.column(headerViews, gap: UI.Space.tight), UI.space()]
        if section == .year {
            let years = Array((2001...Calendar.current.component(.year, from: Date())).reversed())
            let picker = Choice(
                years.map { "\($0) 年" }, index: years.firstIndex(of: Calendar.current.component(.year, from: year)) ?? 0
            ) { [weak self] i in
                self?.year = Calendar.current.date(from: DateComponents(year: years[i], month: 1, day: 1)) ?? Date()
                self?.reload()
            }
            children.append(picker)
        }
        if machines.count > 1 && showsReport && (section != .keyboard || (recorder.keyboard.showsSummary && recorder.keyboard.source != .history)) {
            children.append(machinePicker())
        }
        if section == .overview {
            let button = ActionButton(customising ? "完成" : "自定义", icon: "slider.horizontal.3") { [weak self] in
                self?.customising.toggle()
                self?.periodChanged()
                self?.render(top: true)
            }
            children.append(button)
        } else if section == .replay, !report.rows.isEmpty {
            children.append(immersionButton())
        } else if section == .keyboard, recorder.keyboard.mode == .cinema {
            children.append(UI.label("14 × 6 个键帽像素", .secondary))
        } else if section == .keyboard, recorder.keyboard.hasDateFilter,
                  !recorder.keyboard.showsSummary || recorder.keyboard.source == .history {
            children.append(UI.label("本机回放库", .secondary))
        } else if section == .keyboard && recorder.paused {
            children.append(UI.label("记录已暂停", .secondary))
            children.append(ActionButton("继续记录") { [weak self] in self?.recorder.togglePause() })
        } else if detail == nil && Section.modules.contains(section)
            && (section != .keyboard || recorder.keyboard.mode != .live) {
            let enabled = recorder.preferences.enabled.contains(section)
            let needsAccess = section == .keyboard && enabled && !recorder.keyboardAvailable && !recorder.paused
            if !enabled || needsAccess {
                children.append(UI.row([
                    UI.icon(needsAccess ? "lock.fill" : "pause.circle", 14, color: .secondaryLabelColor),
                    UI.label(needsAccess ? "需要输入监控权限" : "记录已关闭", .secondary),
                    jump("前往设置", .settings),
                ]))
            }
        }
        return UI.row(children, gap: UI.Space.row)
    }
    func machinePicker() -> NSView {
        let ids = machines.keys.sorted()
        let names = ids.map { id in
            id == recorder.machine ? "这台 Mac" : (machines[id] ?? "Mac") + " · " + String(id.prefix(4))
        }
        let choice = Choice(["全部 Mac"] + names, index: machine.flatMap { ids.firstIndex(of: $0) }.map { $0 + 1 } ?? 0) {
            [weak self] i in
            self?.machine = i == 0 ? nil : ids[i - 1]
            self?.activityOffset = 0
            self?.replayIndex = nil
            self?.reload()
        }
        choice.widthAnchor.constraint(lessThanOrEqualToConstant: 156).isActive = true
        choice.setAccessibilityLabel("设备")
        return choice
    }

    func trendPicker(_ options: [(String, [Metric])], values: Values, get: (Frame) -> Values) {
        let available = options.filter { option in option.1.contains { values[$0] != nil } }
        guard !available.isEmpty else { return }
        let index = available.firstIndex { $0.1.first == trendMetric } ?? 0
        let (title, keys) = available[index]
        let choice = Choice(available.map(\.0), index: index) { [weak self] i in
            self?.trendMetric = available[i].1.first
            self?.render()
        }
        choice.setAccessibilityLabel("选择趋势指标")
        add(chart(title, keys, unitControl: true, picker: available.count > 1 ? choice : nil, get: get))
    }

    func chart(
        _ title: String, _ keys: [Metric], unitControl: Bool = false,
        picker: NSView? = nil, compact: Bool = false,
        get: (Frame) -> Values = { $0.stats }
    ) -> NSView {
        let rows = report.rows.filter { $0.event == nil }
        let span = (rows.last?.date ?? Date()).timeIntervalSince(rows.first?.date ?? Date())
        let unit = unitControl ? trendUnit : 0
        let component: Calendar.Component?
        switch unit {
        case 1: component = .hour
        case 2: component = .day
        case 3: component = .weekOfYear
        case 4: component = .month
        default: component = span < 4 * 3600 ? nil : span <= 36 * 3600 ? .hour : span < 150 * 86400 ? .day : .month
        }
        var points = [Date: Values]()
        let calendar = Calendar.current
        for row in rows {
            let date = component.flatMap { calendar.dateInterval(of: $0, for: row.date)?.start } ?? row.date
            let v = get(row)
            guard keys.contains(where: { v[$0] != nil }) else { continue }
            if points[date] == nil { points[date] = v } else { points[date]?.merge(v) }
        }
        let dates = points.keys.sorted()
        let values = dates.compactMap { points[$0] }
        let colors = UI.seriesColors
        let series = keys.enumerated().compactMap { i, key -> Trend.Series? in
            let samples = values.map { $0[key] }
            guard samples.contains(where: { $0 != nil }) else { return nil }
            return Trend.Series(title: key.title, metric: key, color: colors[i % colors.count], samples: samples)
        }
        var legend: [NSView] = dates.count < 2 ? [] : series.map { item in
            var entry: [NSView] = [UI.icon("circle.fill", 8, color: item.color), UI.label(item.title, .caption)]
            if section == .overview { entry.append(UI.label(report.total.stats.text(item.metric), .amount)) }
            return UI.row(entry, gap: UI.Space.tight)
        }
        var unitPicker: Choice?
        if unitControl && (rows.count > 1 || trendUnit != 0) {
            let control = Choice(["自动", "按小时", "按日", "按周", "按月"], index: trendUnit) { [weak self] value in
                guard let self else { return }
                let changeResolution = (self.trendUnit == 1) != (value == 1)
                self.trendUnit = value
                if changeResolution && self.range.duration > 3 * 86400 { self.reload() } else { self.render() }
            }
            if range.duration > 32 * 86400 { control.item(at: 1)?.isEnabled = false }
            control.setAccessibilityLabel("趋势时间单位")
            if compact { unitPicker = control } else { legend.append(control) }
        }
        let controls = UI.row(legend, gap: UI.Space.section)
        let header = compact ? UI.title(title, trailing: unitPicker)
            : picker.map { UI.row([$0, UI.space(), controls]) } ?? UI.title(title, trailing: legend.isEmpty ? nil : controls)
        guard let first = dates.first else {
            return UI.card([header, UI.label("暂无记录", .secondary)])
        }
        let keyboard = section == .keyboard && recorder.keyboard.source != .diary
        let inspect: (Date) -> Void = { [weak self] date in
            guard let self else { return }
            if keyboard {
                // Imported days need not have any general diary timeline.
                let bucket = component.flatMap { calendar.dateInterval(of: $0, for: date) }
                let range = self.range
                self.from = max(bucket?.start ?? date, range.start)
                self.to = min(bucket?.end.addingTimeInterval(-1) ?? date, range.end.addingTimeInterval(-1))
                self.select(.custom)
            } else {
                self.review(at: date)
            }
        }
        if dates.count == 1 {
            let date = ActionButton(Fmt.date(first, section == .year ? "M 月 d 日" : "MM/dd HH:mm")) { inspect(first) }
            date.isBordered = false
            date.contentTintColor = .linkColor
            date.toolTip = keyboard ? "查看这段时间的键盘统计" : "查看当天的时间回溯"
            let readings = series.map { ($0.title, $0.metric.format($0.samples[0])) }
            if compact { return UI.card([header, date, UI.details(readings, columns: 1)]) }
            return UI.card([header, UI.row([date, UI.space(), UI.details(readings, columns: readings.count)])])
        }
        let chart = Trend(dates: dates, series: series, height: section == .overview || compact ? 144 : 180)
        chart.selected = inspect
        if compact { return UI.card([header, UI.row([controls, UI.space()]), chart], gap: UI.Space.small) }
        return UI.card([header, chart], gap: UI.Space.small)
    }
    func visit(_ section: Section, from start: Date, to end: Date) {
        from = start
        to = end
        period = .custom
        navigate(section)
    }
    func review(at date: Date) {
        replayDate = date
        visit(.replay, from: date, to: date)
    }
    func eventTime(_ date: Date) -> NSButton {
        let time = ActionButton(Fmt.date(date)) { [weak self] in self?.review(at: date) }
        time.isBordered = false
        time.contentTintColor = .systemBlue
        time.font = UI.Style.timestamp.font
        time.toolTip = "回溯到 " + Fmt.date(date, "yyyy/MM/dd HH:mm:ss")
        return time.fixed(93)
    }
    func eventList(_ events: [Frame], limited: Bool) -> NSView {
        let all = UI.link("全部事件") { [weak self] in self?.navigate(.events) }
        var content: [NSView] = [UI.title(limited ? "最近事件" : "事件时间线", symbol: "calendar", trailing: limited ? all : nil)]
        if events.isEmpty { content.append(UI.label("暂无事件", .secondary)) }
        for frame in events.prefix(limited ? 2 : 30) {
            guard let event = frame.event else { continue }
            let time = eventTime(frame.date)
            let icon = UI.icon(
                event.warning ? "exclamationmark.triangle.fill" : "circle.fill", 13,
                color: event.warning ? .systemOrange : .systemBlue)
            let detail = (machine == nil ? (machines[frame.machine] ?? "") + "  " : "") + event.detail
            let heading = UI.label(event.title, .emphasis)
            if event.warning { heading.setAccessibilityLabel("需要关注，" + event.title) }
            heading.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            let description = UI.label(detail, .secondary)
            description.toolTip = detail
            content.append(UI.row([time, icon, heading, description, UI.space()], gap: UI.Space.row))
        }
        return UI.card(content)
    }
}

private extension Section {
    var statisticsHelp: String? {
        switch self {
        case .overview:
            return "活跃占比为活跃时间占使用时间的比例。最近 60 秒内有操作的时间记为活跃。小图按各自峰值缩放，点按标题查看详情。读写量从第二次连续采样开始统计。"
        case .keyboard:
            return "「全部来源」合并日记汇总和本机回放库。选择「全部」可从最早的按键或点击开始查看。选其他单台 Mac 时只看它的日记。\n\n日记不保留顺序，重叠次数只能估算。同一小时内，同一应用的同一键位或鼠标按钮取两边较大值。组合键和连发只来自日记。\n\n「回放记录」只看导入的 Key Diary 数据和手动录制的演示。回放库单独管理，可能包含敏感信息。"
        case .mouse:
            return "距离按主显示器的点距估算，包含触控板和惯性滚动。"
        case .apps:
            return "实时数据按进程父子关系归组，系统历史按 PowerLog 进程组估算。短时或受限进程可能遗漏。写入占比以已记录进程的总写入量计算，多核 CPU 占用可超过 100%。"
        case .disks:
            return "日均值只计有读写记录的日期。实体盘读写取自驱动增量，SMART 累计值从出厂起算。应用排行始终统计整机。"
        case .performance:
            return "温度和风扇读数取决于设备提供的传感器。热状态由 macOS 提供。"
        case .memory:
            return "换入、换出按虚拟内存页折算。内存页可能被压缩，不能与磁盘读写量直接相加。"
        case .network:
            return "整机流量来自物理网络接口，应用流量来自 nettop。短时连接可能遗漏，不记录网址或通信内容。"
        case .battery:
            return "健康度按满充容量和设计容量估算。充电次数按记录到的充电状态变化统计。"
        case .events:
            return "连接中断可能来自主动推出或物理断开。系统诊断报告时间可能晚于实际故障。"
        case .replay:
            return "按时间顺序逐条播放，采样间的空白会跳过。画面随记录的本地时间变化。应用名取本次采样中前台时间最长的应用。按空格播放或暂停，拖动滑块可定位。"
        case .compare:
            return "日均值只计算有记录的日期，分界日计入后段。同一采样区间可能包含多个前台应用，不能据此推断因果。AI 工具名单可在设置中修改。"
        default: return nil
        }
    }
}
