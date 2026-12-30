import AppKit

extension Dashboard {
    func overview() {
        let s = report.total.stats
        let sections = ["使用摘要", "读写趋势", "系统资源", "应用排行", "硬盘健康", "系统事件"]
        func visible(_ i: Int) -> Bool { !recorder.defaults.bool(forKey: "hide.\(i)") }
        if customising {
            let checkboxes = sections.enumerated().map { i, title in
                Toggle(title, visible(i)) { [weak self] on in
                    self?.recorder.defaults.set(!on, forKey: "hide.\(i)")
                }
            }
            let history = Toggle("无记录时显示导入入口", !recorder.defaults.bool(forKey: "dismissedHistory")) { [weak self] on in
                self?.recorder.defaults.set(!on, forKey: "dismissedHistory")
            }
            add(UI.card([
                UI.title("概览区块", symbol: "square.grid.2x2"), UI.row(Array(checkboxes.prefix(3)), equal: true),
                UI.row(Array(checkboxes.suffix(3)), equal: true),
            ]))
            add(UI.card([UI.row([history, UI.space(), historyButton()])]))
            return
        }
        guard sections.indices.contains(where: visible) else {
            add(UI.empty("点按「自定义」选择要显示的区块", icon: "square.grid.2x2"))
            return
        }
        if report.days.isEmpty {
            let offer = period == .today && machine == recorder.machine && !recorder.defaults.bool(forKey: "dismissedHistory")
            let data = UI.link("数据管理") { [weak self] in self?.showSettings(.data) }
            add(UI.empty("这段时间暂无使用记录", icon: "calendar", action: offer ? historyButton() : data))
            if visible(5) && !report.events.isEmpty { add(eventList(report.events, limited: true)) }
            return
        }
        let start = stack.arrangedSubviews.count
        let recent = visible(5) ? report.events : []
        let warning = recent.first { $0.event?.warning == true }
        if let frame = warning, let event = frame.event {
            let label = UI.label(event.title, .heading)
            label.toolTip = event.detail
            label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            let time = eventTime(frame.date)
            add(UI.card([UI.row([
                UI.icon("exclamationmark.triangle.fill", 16, color: .systemOrange), label, time,
                UI.label(event.detail, .secondary), UI.space(), UI.link("查看事件") { [weak self] in
                    self?.navigate(.events)
                    self?.eventFilter = 1
                },
            ])]))
        }

        let used = report.groups.values.filter { $0.stats.n(.foreground) > 0 }
        let activity = visible(0) ? activityCard(s, apps: used.count) : nil
        let apps = visible(3) ? ranking(used.isEmpty ? .write : .foreground, limit: 4) : nil
        if let activity, let apps {
            add(UI.pair(activity, apps))
        } else if let card = activity ?? apps {
            add(card)
        }
        if visible(2) { resourceCards() }
        if visible(1), s[.read] != nil || s[.write] != nil {
            add(chart("硬盘读写", [.read, .write], unitControl: true))
        }
        if visible(4) { driveList(compact: true) }
        let other = recent.filter { $0.id != warning?.id }
        if !other.isEmpty { add(eventList(other, limited: true)) }
        if stack.arrangedSubviews.count == start { add(UI.empty("所选区块在这段时间暂无记录", icon: "calendar")) }
    }

    private func activityCard(_ s: Values, apps: Int) -> NSView? {
        var content = [NSView]()
        var times = [NSView]()
        if let fraction = RatioRing.share(s[.active], of: s[.awake]) {
            times.append(RatioRing("活跃占比", fraction: fraction, color: .systemBlue, size: 108))
        }
        var readings = [NSView]()
        for (metric, icon) in [(Metric.awake, "clock"), (.active, "bolt.fill")] where s[metric] != nil {
            readings.append(UI.metric(metric.title, s.text(metric), icon, primary: metric == .awake,
                                      color: metric == .awake ? .systemBlue : .systemTeal))
        }
        if !readings.isEmpty {
            times.append(times.isEmpty ? UI.row(readings, equal: true) : UI.column(readings))
            content.append(UI.row(times, gap: UI.Space.inset))
        }
        var counts: [NSView] = []
        func count(_ name: String, _ value: String, _ target: Section) {
            let amount = UI.label(value, .amount)
            let line = UI.row([UI.icon(target.icon, 15, color: .secondaryLabelColor), amount], gap: UI.Space.tight)
            line.toolTip = name + "  " + value
            amount.setAccessibilityLabel(name)
            counts.append(line)
        }
        if apps > 0 { count("使用过的应用", "\(apps) 个", .apps) }
        if s[.keys] != nil { count("键盘敲击", s.text(.keys), .keyboard) }
        if s[.clicks] != nil { count("鼠标点击", s.text(.clicks), .mouse) }
        if !counts.isEmpty {
            if !content.isEmpty { content.append(UI.divider()) }
            content.append(UI.row(counts, equal: true))
        }
        return content.isEmpty ? nil : UI.card(content, tinted: true, balanceRows: true)
    }

    private func resourceCards() {
        var cards = [NSView]()
        let s = report.total.stats
        func resource(_ title: String, _ key: Metric, _ section: Section, _ color: NSColor,
                      value: (Values) -> Double?) {
            guard let total = value(s) else { return }
            let heading = UI.link(title) { [weak self] in self?.navigate(section) }
            heading.contentTintColor = .secondaryLabelColor
            heading.toolTip = "查看" + section.title
            let values = report.rows.compactMap { row in value(row.stats).map { (row.date, $0) } }
            var views: [NSView] = [
                UI.row([UI.icon(section.icon, 15, color: color), heading, UI.space()], gap: UI.Space.tight),
                UI.number(title, key.format(total), primary: false),
            ]
            if let plot = Sparkline(values, color: color, title: title, metric: key) { views.append(plot) }
            cards.append(UI.card(views, gap: UI.Space.tight))
        }
        resource("CPU 平均", .cpu, .performance, .systemBlue) { $0[.cpu] }
        resource("内存峰值", .memoryPeak, .memory, .systemIndigo) { $0[.memoryPeak] }
        resource("网络流量", .down, .network, .systemTeal) { $0.transfer(.down, .up) }
        guard let first = cards.first else { return }
        let row = UI.row(cards, gap: UI.Space.section, equal: true)
        for card in cards.dropFirst() { card.heightAnchor.constraint(equalTo: first.heightAnchor).isActive = true }
        add(row)
    }

    func systemPage() {
        let s = report.total.stats
        func trends(_ first: NSView?, _ second: NSView?) {
            if let first, let second {
                add(UI.pair(first, second))
            } else if let single = first ?? second {
                add(single)
            }
        }
        func rankedTrend(_ title: String, _ series: [Metric], _ metric: Metric) {
            let ranking = ranking(metric, limit: 5)
            let plot = series.contains { s[$0] != nil }
                ? chart(title, series, unitControl: true, compact: ranking != nil) : nil
            trends(plot, ranking)
        }
        func tile(_ metric: Metric, _ icon: String, _ title: String? = nil) -> UI.Tile {
            (title ?? metric.title, s.text(metric), icon)
        }
        func details(_ title: String, _ keys: [Metric], symbol: String) {
            let pairs = keys.compactMap { key in s[key].map { (key.title, key.format($0)) } }
            guard !pairs.isEmpty else { return }
            add(UI.card([UI.title(title, symbol: symbol), UI.details(pairs)]))
        }
        let extra = report.total.telemetry
        let metrics: [Metric]
        switch section {
        case .keyboard: metrics = [.keys, .shortcuts, .repeats]
        case .mouse: metrics = [.clicks, .movement, .scroll, .left, .right, .other]
        case .performance: metrics = [.cpu, .gpu, .cpuPeak, .temperature, .gpuTemperature, .thermal, .fan]
        case .memory: metrics = [.memory, .compressed, .swap, .swapIn, .swapOut, .pressure, .memoryPeak, .swapPeak]
        case .network: metrics = [.up, .down]
        case .battery: metrics = [.level, .health, .charging, .charges, .cycles]
        default: return
        }
        if !metrics.contains(where: { s[$0] != nil }) {
            add(UI.empty("这段时间暂无记录", icon: section.icon))
            if section == .network { processTable(.down) }
            if section == .performance { processTable(.cpu) }
            if section == .memory { processTable(.memoryPeak) }
            return
        }
        switch section {
        case .keyboard:
            if detail == .keys {
                let counts = report.total.keys.sorted { $0.value > $1.value }
                let total = counts.reduce(0.0) { $0 + Double($1.value) }
                guard total > 0 else {
                    add(UI.empty("这段时间暂无键位记录", icon: "keyboard"))
                    return
                }
                let rows = counts.map { code, count in
                    let share = Double(count) * 100 / total
                    return DiaryTable.Row(code, [code, "\(count)", Metric.cpu.format(share)], [Double(count), share])
                }
                add(UI.card([DiaryTable(["物理键码", "次数", "占比"], rows: rows, height: 480, barColumn: 1)]))
                return
            }
            add(UI.grid([tile(.keys, "keyboard"), tile(.shortcuts, "command"), tile(.repeats, "repeat")], tinted: true))
            var tools: [NSView] = [UI.heatScale()]
            if !report.total.keys.isEmpty { tools.append(detailLink(.keys)) }
            add(UI.card([
                UI.title("键位热图", symbol: "keyboard", trailing: UI.row(tools, gap: UI.Space.section)),
                KeyMap(report.total.keys),
            ]))
            add(chart("输入习惯", [.keys, .shortcuts], unitControl: true))
        case .mouse:
            add(UI.grid([
                tile(.clicks, "computermouse"), tile(.movement, "arrow.up.left.and.arrow.down.right"), tile(.scroll, "scroll"),
            ], tinted: true))
            let buttons: [Metric] = [.left, .right, .other]
            let pointer = s[.movement] != nil || s[.scroll] != nil
            var clicks: NSView?
            if buttons.contains(where: { s.n($0) > 0 }) {
                add(UI.card([UI.title("按键分布"), UI.distribution(buttons.map { ($0.title, s.n($0), s.text($0)) })]))
                clicks = chart("点击趋势", buttons, unitControl: true, compact: pointer)
            } else if s[.clicks] != nil {
                clicks = chart("鼠标点击", [.clicks], unitControl: true, compact: pointer)
            }
            trends(clicks, pointer ? chart("指针与滚动", [.movement, .scroll], compact: clicks != nil) : nil)
        case .performance:
            let temperatures = s[.temperature] != nil || s[.gpuTemperature] != nil
            if detail == .sensors {
                add(UI.grid([tile(.temperature, "thermometer", "CPU 温度"), tile(.gpuTemperature, "thermometer"),
                             tile(.fan, "wind")], tinted: true))
                let fan = s[.fan] != nil
                trends(temperatures ? chart("传感器温度", [.temperature, .gpuTemperature], unitControl: true, compact: fan) : nil,
                       fan ? chart("风扇转速", [.fan], unitControl: !temperatures, compact: temperatures) : nil)
                if let sensors = extra?.sensors, !sensors.isEmpty {
                    let pairs = sensors.sorted { $0.key < $1.key }.map { key, value in
                        (key, (key.hasPrefix("F") ? Metric.fan : Metric.temperature).format(value))
                    }
                    let label = extra?.thermalAt.map { Fmt.date($0, "MM/dd HH:mm:ss") } ?? ""
                    add(UI.card([UI.title("传感器读数", symbol: "thermometer",
                                          trailing: UI.label(label, .secondary)), UI.details(pairs)]))
                }
                return
            }
            let gauges = rings(s, [(.cpu, "CPU 平均", .systemBlue), (.gpu, "GPU 平均", .systemTeal)])
            var facts = [NSView]()
            if s[.cpuPeak] != nil { facts.append(UI.line("CPU 峰值", s.text(.cpuPeak))) }
            if s[.thermal] != nil { facts.append(statusLine(.thermal, s)) }
            if temperatures || s[.fan] != nil { facts.append(UI.row([detailLink(.sensors), UI.space()])) }
            addIndicators(gauges, facts)
            rankedTrend("处理器负载", [.cpu, .gpu], .cpu)
            details("CPU 时间分布", [.userCPU, .kernelCPU, .niceCPU, .idleCPU], symbol: "cpu")
            details("GPU 资源", [.renderer, .tiler, .gpuAllocated, .gpuMemory, .gpuDriver], symbol: "square.stack.3d.up")
        case .memory:
            if detail == .swap {
                add(UI.grid([tile(.swapPeak, "arrow.triangle.2.circlepath"), tile(.swapIn, "arrow.down.circle"),
                             tile(.swapOut, "arrow.up.circle")], tinted: true))
                let transfers = s[.swapIn] != nil || s[.swapOut] != nil
                trends(transfers ? chart("内存交换与磁盘写入", [.swapIn, .swapOut, .write], unitControl: true, compact: s[.swap] != nil) : nil,
                       s[.swap] != nil ? chart("Swap 占用", [.swap], compact: transfers) : nil)
                return
            }
            var content: [NSView] = []
            if s[.pressure] != nil { content.append(statusLine(.pressure, s)) }
            let tiles = [tile(.memory, "memorychip"), tile(.memoryPeak, "chart.bar"), tile(.compressed, "arrow.down.right.and.arrow.up.left")]
                .filter { $0.1 != "—" }
            if !tiles.isEmpty { content.append(UI.row(tiles.map { UI.metric($0.0, $0.1, $0.2) }, equal: true)) }
            if [Metric.swap, .swapIn, .swapOut, .swapPeak].contains(where: { s[$0] != nil }) {
                if !content.isEmpty { content.append(UI.divider()) }
                var swap: [NSView] = []
                if s[.swap] != nil { swap.append(UI.line("Swap 占用", s.text(.swap))) }
                if s[.swapPeak] != nil { swap.append(UI.line("Swap 峰值", s.text(.swapPeak))) }
                var row: [NSView] = [UI.row(swap, gap: UI.Space.page, equal: true), UI.space()]
                if s[.swapIn] != nil || s[.swapOut] != nil || s[.swapPeak] != nil { row.append(detailLink(.swap)) }
                content.append(UI.row(row, gap: UI.Space.page))
            }
            add(UI.card(content, tinted: true))
            rankedTrend("内存与 Swap 占用", [.memory, .compressed, .swap], .memoryPeak)
            details("内存分项", [.wired, .internalBytes, .purgeable, .freeBytes, .fileBacked, .swapTotal], symbol: "memorychip")
            details("分页与压缩", [.pageIn, .pageOut, .compressedIn, .compressedOut, .faults], symbol: "arrow.left.arrow.right")
        case .network:
            add(transferSummary(s, .down, .up, symbol: "network", title: "总流量"))
            rankedTrend("网络流量", [.down, .up], .down)
            if let links = extra?.interfaces, !links.isEmpty {
                let columns: [Metric] = interfaceErrors ? [.errorsIn, .errorsOut, .drops]
                    : [.down, .up, .packetsIn, .packetsOut]
                let choice = Choice(["流量与数据包", "错误与丢包"], index: interfaceErrors ? 1 : 0) { [weak self] index in
                    self?.interfaceErrors = index == 1
                    self?.render()
                }
                choice.setAccessibilityLabel("网络接口指标")
                let rows = links.sorted { $0.key < $1.key }.map { name, values in
                    DiaryTable.Row(name, [name] + columns.map(values.text), columns.map(values.n))
                }
                add(UI.card([UI.title("网络接口", symbol: "network",
                                      help: "按系统接口名统计。整机总量已经包含这些接口，虚拟网络与回环不重复累计。", trailing: choice),
                             DiaryTable(["接口"] + columns.map(\.title), rows: rows, height: 206, barColumn: 1)]))
            }
            if let date = extra?.trafficAt {
                let result = extra?.trafficFailed == true ? "未取得数据" : "读取成功"
                add(UI.line("应用流量最近探测", Fmt.date(date, "MM/dd HH:mm:ss") + " · " + result))
            }
        case .battery:
            if detail == .charging {
                add(UI.grid([tile(.charges, "bolt"), tile(.charging, "powerplug"), tile(.awake, "clock")], tinted: true))
                add(chart("充电次数", [.charges], unitControl: true))
                return
            }
            let gauges = rings(s, [(.level, "电量", .systemBlue), (.health, "健康度", .systemTeal)])
            var facts = [NSView]()
            if s[.charging] != nil { facts.append(UI.line("充电状态", s.text(.charging))) }
            if s[.cycles] != nil { facts.append(UI.line("循环次数", s.text(.cycles))) }
            if s[.charges] != nil { facts.append(UI.row([detailLink(.charging), UI.space()])) }
            addIndicators(gauges, facts)
            if s[.level] != nil || s[.health] != nil { add(chart("电量与电池健康", [.level, .health], unitControl: true)) }
            details("供电与容量", [.externalPower, .voltage, .amperage, .batteryTemperature, .rawCapacity,
                                .fullCapacity, .designCapacity], symbol: "bolt")
        default: break
        }
    }

    private func rings(_ s: Values, _ items: [(Metric, String, NSColor)]) -> [NSView] {
        items.compactMap { key, title, color in
            guard let value = RatioRing.share(s[key], of: 100) else { return nil }
            return RatioRing(title, fraction: value, color: color)
        }
    }

    private func addIndicators(_ gauges: [NSView], _ facts: [NSView]) {
        var items = gauges
        items.append(facts.isEmpty ? UI.space() : UI.column(facts))
        add(UI.card([UI.row(items, gap: UI.Space.page)], tinted: true))
    }

    private func statusLine(_ key: Metric, _ s: Values) -> NSView {
        let value = s.n(key)
        let severe = value >= (key == .pressure ? 4 : 3)
        let color: NSColor = severe ? .systemRed : value >= 2 ? .systemOrange : .systemGreen
        let dot = UI.icon("circle.fill", 9, color: color)
        let state = UI.label(s.text(key), .heading)
        if key == .thermal {
            return UI.row([UI.label(key.title, .secondary), UI.space(), dot, state])
        }
        return UI.row([dot, UI.label(key.title, .emphasis), state, UI.space()])
    }

    func transferSummary(_ s: Values, _ first: Metric, _ second: Metric, symbol: String, title: String) -> NSView {
        let items = [first, second].compactMap { key in s[key].map { (key.title, $0, key.format($0)) } }
        guard items.count == 2, let sum = s.transfer(first, second) else {
            if let item = items.first { return UI.card([UI.metric(item.0, item.2, symbol)], tinted: true) }
            return UI.empty("暂无" + title + "记录", icon: symbol)
        }
        return UI.card([UI.row([
            UI.metric(title, Fmt.bytes(sum), symbol).fixed(158), UI.distribution(items, height: 16),
        ], gap: UI.Space.page)], tinted: true)
    }
}

private extension Values {
    func transfer(_ first: Metric, _ second: Metric) -> Double? {
        guard self[first] != nil || self[second] != nil else { return nil }
        return n(first) + n(second)
    }
}
