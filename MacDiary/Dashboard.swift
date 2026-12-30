import AppKit

final class Dashboard: NSViewController {
    let recorder: Recorder
    let scroll = NSScrollView()
    let page = FlippedView()
    let stack = UI.column([], gap: 16)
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
    var showSystem = true
    var appSort = Metric.foreground
    var appFilter = ""
    var yearMetric = Metric.active
    var compareApp: String?
    var replayDate: Date?
    var replayIndex: Int?
    var replayDetail: NSStackView?
    var replayTime: NSTextField?
    var trendUnit = 0
    var trendMetric = 0
    var customising = false
    var trace: FolderTrace?
    var budgetFields = [NSTextField]()
    var budgetID: String?
    var settingsStart = Date()
    var settingsEnd = Date()
    var errorText: String?
    private var request = 0
    private var resetScroll = true
    private var lastFetched = Date.distantPast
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
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.documentView = page
        page.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            page.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            page.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            page.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.topAnchor.constraint(equalTo: page.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: page.bottomAnchor, constant: -30),
            stack.leadingAnchor.constraint(equalTo: page.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: page.trailingAnchor, constant: -24),
        ])
    }
    func show(_ section: Section) {
        _ = view
        self.section = section
        appName = nil
        appFilter = ""
        trendUnit = 0
        trendMetric = 0
        customising = false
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
        replayIndex = nil
        replayDate = nil
        resetScroll = true
        trendUnit = 0
        periodChanged()
        reload()
    }
    func update() {
        guard section != .settings, section != .replay, !customising, trace == nil,
            !(view.window?.firstResponder is NSTextView), !scroll.contentView.inLiveResize
        else { return }
        if range.duration > 32 * 86400 && Date().timeIntervalSince(lastFetched) < 600 { return }
        if period != .today && Date().timeIntervalSince(lastFetched) < 4 { return }
        reload()
    }
    func reload() {
        request += 1
        let version = request
        let machine = machine
        let selectedRange = range
        let compact = selectedRange.duration > 32 * 86400 && section != .replay
        let settings = section == .settings
        let timeline = section == .replay
        let hours = selectedRange.duration > 90000 || Date().timeIntervalSince(selectedRange.start) > 4 * 3600
        recorder.work({ store -> (Report, [String: String]) in
            var rows = [Frame]()
            if timeline {
                rows = try store.timeline(selectedRange, machine: machine)
            } else if !settings {
                rows = try store.load(selectedRange, machine: machine, compact: compact, useHours: hours)
            }
            return (Report(rows, timeline: timeline), try store.computers())
        }) { [weak self] result in
            guard let self, self.request == version else { return }
            switch result {
            case .success(let data):
                self.report = data.0
                self.machines = data.1
                self.errorText = nil
            case .failure(let error):
                self.report = Report([])
                self.errorText = error.localizedDescription
            }
            self.lastFetched = Date()
            self.render()
        }
    }
    func render(top: Bool = false) {
        let offset = top || resetScroll ? NSPoint.zero : scroll.contentView.bounds.origin
        resetScroll = false
        trace?.stop()
        trace = nil
        replayDetail = nil
        replayTime = nil
        for view in stack.arrangedSubviews { view.removeFromSuperview() }
        header()
        if let error = errorText ?? recorder.failure {
            add(UI.empty("记录不可用 · " + error, icon: "exclamationmark.triangle"))
        }
        if section != .settings, Section.modules.contains(section), !recorder.preferences.enabled.contains(section) {
            add(UI.row([UI.note("此模块已关闭，仍可查看历史记录。"), UI.space(), jump("前往设置", .settings)]))
        }
        switch section {
        case .overview: overview()
        case .apps: applications()
        case .disks: disks()
        case .keyboard, .mouse, .performance, .memory, .network, .battery: systemPage()
        case .events: events()
        case .replay: replay()
        case .year: annual()
        case .compare: compare()
        case .settings: settings()
        }
        view.layoutSubtreeIfNeeded()
        scroll.contentView.scroll(to: offset)
        scroll.reflectScrolledClipView(scroll.contentView)
    }
    func add(_ child: NSView) { UI.append(child, to: stack) }
    func jump(_ title: String, _ section: Section) -> NSButton {
        ActionButton(title) { [weak self] in self?.navigate(section) }
    }
    private func header() {
        let title: String
        if section == .overview {
            title = period == .today ? "今日概览" : (period == .custom ? "区间概览" : period.title + "概览")
        } else if section == .year {
            title = Fmt.date(year, "yyyy 年") + "度报告"
        } else {
            title = section.title
        }
        let heading = UI.label(title, size: 27, weight: .bold)
        let start = period == .all ? report.rows.first?.date ?? Date() : range.start
        let end = range.end.addingTimeInterval(-1)
        var subtitle =
            Calendar.current.isDate(start, inSameDayAs: end)
            ? Fmt.date(start, "yyyy 年 M 月 d 日    EEEE")
            : Fmt.date(start, "yyyy 年 M 月 d 日") + "  –  " + Fmt.date(end, "yyyy 年 M 月 d 日")
        if section == .settings { subtitle = "记录偏好、隐私与本地数据" }
        if section == .year { subtitle = "共记录 \(report.days.count) 天" }
        if recorder.paused { subtitle += "    ·    已暂停" }
        let headingGroup = UI.column([heading, UI.label(subtitle, size: 12, color: .secondaryLabelColor)], gap: 5)
        var children: [NSView] = [headingGroup, UI.space()]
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
        if machines.count > 1 && section != .settings { children.append(machinePicker()) }
        if section == .overview {
            let button = ActionButton(customising ? "完成" : "自定义", icon: "slider.horizontal.3") { [weak self] in
                self?.customising.toggle()
                self?.render()
            }
            children.append(button)
        }
        add(UI.row(children))
        if period == .custom, section != .settings, section != .year {
            add(
                UI.row([
                    UI.label("从"),
                    DayPicker(from) { [weak self] date in
                        self?.from = date
                        self?.reload()
                    },
                    UI.label("到"),
                    DayPicker(to) { [weak self] date in
                        self?.to = date
                        self?.reload()
                    }, UI.space(),
                ]))
        }
    }
    func machinePicker() -> NSView {
        let ids = machines.keys.sorted()
        let names = ids.map { id in
            id == recorder.machine ? "这台 Mac" : (machines[id] ?? "Mac") + " · " + String(id.prefix(4))
        }
        return Choice(["全部 Mac"] + names, index: machine.flatMap { ids.firstIndex(of: $0) }.map { $0 + 1 } ?? 0) {
            [weak self] i in
            self?.machine = i == 0 ? nil : ids[i - 1]
            self?.replayIndex = nil
            self?.reload()
        }
    }

    func chart(
        _ title: String, _ keys: [Metric], source: [Frame]? = nil, unitControl: Bool = false,
        get: (Frame) -> Values = { $0.stats }
    ) -> NSView {
        let rows = (source ?? report.rows).filter { $0.event == nil }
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
        let colors: [NSColor] = [.systemBlue, .systemTeal, .systemOrange]
        let series = keys.enumerated().map { i, key in
            Trend.Series(title: key.title, metric: key, color: colors[i % 3], samples: values.map { $0[key] })
        }
        let chart = Trend(dates: dates, series: series)
        chart.selected = { [weak self] date in self?.review(at: date) }
        var legend: [NSView] = []
        for item in series {
            legend.append(UI.icon("circle.fill", 8, color: item.color))
            legend.append(UI.label(item.title, size: 12, color: .secondaryLabelColor))
        }
        if unitControl {
            let control = Choice(["自动", "按小时", "按日", "按周", "按月"], index: trendUnit) { [weak self] value in
                self?.trendUnit = value
                self?.render()
            }
            if range.duration > 32 * 86400 { control.item(at: 1)?.isEnabled = false }
            legend.append(control)
        }
        return UI.card([UI.title(title, trailing: UI.row(legend, gap: 6)), chart], gap: 8)
    }
    func review(at date: Date) {
        from = date
        to = date
        period = .custom
        replayDate = date
        navigate(.replay)
    }
    func eventList(_ events: [Frame], limited: Bool) -> NSView {
        var content: [NSView] = [UI.title("事件时间线", symbol: "calendar", trailing: limited ? jump("全部事件", .events) : nil)]
        if events.isEmpty { content.append(UI.note("这段时间暂无事件。")) }
        for frame in events.prefix(limited ? 4 : 30) {
            guard let event = frame.event else { continue }
            let time = ActionButton(Fmt.date(frame.date)) { [weak self] in self?.review(at: frame.date) }
            time.isBordered = false
            time.contentTintColor = .systemBlue
            time.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            time.fixed(93)
            let icon = UI.icon(
                event.warning ? "exclamationmark.circle.fill" : "circle.fill", event.warning ? 13 : 8,
                color: event.warning ? .systemOrange : .systemBlue)
            let detail = (machine == nil ? (machines[frame.machine] ?? "") + "  " : "") + event.detail
            content.append(
                UI.row(
                    [
                        time, icon, UI.label(event.title, weight: .medium),
                        UI.label(detail, size: 12, color: .secondaryLabelColor), UI.space(),
                    ], gap: 9))
        }
        return UI.card(content)
    }
}
