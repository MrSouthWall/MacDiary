import AppKit

extension Dashboard {
    func overview() {
        let s = report.total.stats
        let used = report.groups.values.filter { $0.stats.n(.foreground) > 0 }
        let sections = ["使用摘要", "读写趋势", "系统资源", "应用排行", "硬盘健康", "系统事件"]
        func visible(_ i: Int) -> Bool { !recorder.defaults.bool(forKey: "hide.\(i)") }
        if !customising && period == .today && !recorder.defaults.bool(forKey: "dismissedHistory") {
            let importButton = ActionButton(recorder.importing ? "正在导入…" : "导入历史…") { [weak self] in
                self?.confirmHistory()
            }
            importButton.isEnabled = !recorder.importing
            let close = ActionButton("", icon: "xmark") { [weak self] in
                self?.recorder.defaults.set(true, forKey: "dismissedHistory")
                self?.render()
            }
            close.isBordered = false
            close.toolTip = "关闭提示，之后也可在设置中导入"
            add(
                UI.card(
                    [
                        UI.row([
                            UI.icon("clock.arrow.circlepath", 20),
                            UI.note("从本机现有的系统统计中补充近期读写和内存交换记录。"), UI.space(), importButton, close,
                        ])
                    ], inset: 12))
        }
        if customising {
            let checkboxes = sections.enumerated().map { i, title in
                Toggle(title, visible(i)) { [weak self] on in
                    self?.recorder.defaults.set(!on, forKey: "hide.\(i)")
                }
            }
            add(
                UI.card([
                    UI.title("在概览中显示"), UI.row(Array(checkboxes.prefix(3)), equal: true),
                    UI.row(Array(checkboxes.suffix(3)), equal: true),
                ]))
        }
        if visible(0) {
            add(
                UI.grid(
                    [
                        ("电脑使用", s.text(.awake), "clock"),
                        ("活跃时间", s.text(.active), "bolt.fill"),
                        ("使用应用", used.isEmpty ? "—" : "\(used.count) 个", "square.stack.3d.up"),
                        ("键盘敲击", s.text(.keys), "keyboard"),
                        ("鼠标点击", s.text(.clicks), "computermouse"),
                        ("移动距离", s.text(.movement), "arrow.up.left.and.arrow.down.right"),
                    ], tinted: true))
        }
        if visible(1) {
            if s[.write] != nil {
                add(chart("磁盘读写", [.read, .write], unitControl: true))
            } else {
                add(
                    UI.card([
                        UI.title("磁盘读写", symbol: "externaldrive"),
                        UI.note("读写量从连续两次采样开始统计。可在设置中导入系统保留的历史。"),
                        UI.row([jump("查看实体硬盘", .disks), jump("数据设置", .settings), UI.space()]),
                    ]))
            }
        }
        if visible(2) {
            let bytes = s[.down].map { Fmt.bytes($0 + s.n(.up)) } ?? "—"
            add(
                UI.grid([
                    ("硬盘读取", s.text(.read), "arrow.down.circle"), ("硬盘写入", s.text(.write), "arrow.up.circle"),
                    ("网络流量", bytes, "network"),
                    ("CPU 平均", s.text(.cpu), "cpu"), ("内存峰值", s.text(.memoryPeak), "memorychip"),
                    ("Swap 峰值", s.text(.swapPeak), "arrow.triangle.2.circlepath"),
                ]))
        }
        if visible(3) {
            let key: Metric = used.isEmpty ? .write : .foreground
            var leaders: [NSView] = [
                UI.title("应用排行 · " + key.title, symbol: "square.stack.3d.up", trailing: jump("应用详情", .apps))
            ]
            let apps = report.groups.values.filter { $0.stats.n(key) > 0 }.sorted { $0.stats.n(key) > $1.stats.n(key) }
                .prefix(6)
            if let first = apps.first {
                for app in apps {
                    let name = UI.label(app.name, weight: .medium).fixed(155)
                    name.toolTip = app.name
                    let bar = NSProgressIndicator()
                    bar.isIndeterminate = false
                    bar.style = .bar
                    bar.controlSize = .small
                    bar.maxValue = first.stats.n(key)
                    bar.doubleValue = app.stats.n(key)
                    let value = UI.label(app.stats.text(key), size: 12, weight: .medium).fixed(135)
                    value.alignment = .right
                    leaders.append(UI.row([name, bar, value], gap: 16))
                }
            } else {
                leaders.append(UI.note("暂无应用活动。"))
            }
            add(UI.card(leaders))
        }
        if visible(4) {
            var health: [NSView] = [UI.title("硬盘健康", symbol: "externaldrive", trailing: jump("硬盘详情", .disks))]
            for drive in report.total.drives.values.sorted(by: { $0.name < $1.name }) {
                let temp = UI.label(drive.stats.text(.temperature), color: .secondaryLabelColor).fixed(90)
                temp.alignment = .right
                let value = UI.label(
                    drive.stats.text(.health), weight: .semibold,
                    color: drive.stats.n(.warning) == 0 ? .systemBlue : .systemOrange
                ).fixed(55)
                value.alignment = .right
                health.append(UI.row([UI.label(drive.name, weight: .medium), UI.space(), temp, value]))
            }
            if health.count == 1 { health.append(UI.note("此范围没有硬盘健康记录。")) }
            add(UI.card(health))
        }
        if visible(5) { add(eventList(report.events, limited: true)) }
        if !sections.indices.contains(where: visible) { add(UI.empty("点按“自定义”选择要显示的内容。")) }
    }

    func systemPage() {
        let s = report.total.stats
        func tile(_ metric: Metric, _ icon: String, _ title: String? = nil) -> UI.Tile {
            (title ?? metric.title, s.text(metric), icon)
        }
        switch section {
        case .keyboard:
            if !recorder.keyboardAvailable {
                let info =
                    recorder.preferences.enabled.contains(.keyboard)
                    ? "请在系统设置中允许输入监控，授权后重新启用键盘统计。" : "仅统计物理键位的次数，不保存输入文本和按键顺序。"
                add(UI.card([UI.row([UI.note(info), UI.space(), jump("键盘设置", .settings)])]))
            }
            add(
                UI.grid([tile(.keys, "keyboard"), tile(.shortcuts, "command"), tile(.repeats, "repeat")], tinted: true))
            add(
                UI.card([
                    UI.title("键位热图", symbol: "keyboard"), KeyMap(report.total.keys),
                    UI.note("按美式物理键位展示。颜色越深，敲击次数越多。长按连发单独统计。"),
                ]))
            add(chart("输入习惯", [.keys, .shortcuts], unitControl: true))
            let counts = report.total.keys.sorted { $0.value > $1.value }
            if !counts.isEmpty {
                add(
                    UI.card([
                        UI.title("键位明细"),
                        DiaryTable(
                            ["物理键码", "次数", "占比"],
                            rows: counts.map { code, count in
                                DiaryTable.Row(
                                    code,
                                    [code, "\(count)", Metric.cpu.format(Double(count) * 100 / max(1, s.n(.keys)))],
                                    [Double(count), Double(count)])
                            }, height: 200),
                    ]))
            }
        case .mouse:
            add(
                UI.grid(
                    [
                        tile(.clicks, "computermouse"), tile(.movement, "arrow.up.left.and.arrow.down.right"),
                        tile(.scroll, "scroll"), tile(.left, "cursorarrow.click"), tile(.right, "cursorarrow.click.2"),
                        tile(.other, "ellipsis.circle"),
                    ], tinted: true))
            add(chart("点击分布", [.left, .right, .other], unitControl: true))
            add(chart("指针与滚动", [.movement, .scroll]))
            add(UI.note("距离按主显示器的点距估算，包含触控板和惯性滚动。"))
        case .performance:
            add(
                UI.grid(
                    [
                        tile(.cpu, "cpu"), tile(.cpuPeak, "speedometer"), tile(.gpu, "rectangle.on.rectangle"),
                        tile(.temperature, "thermometer", "CPU 温度"), tile(.gpuTemperature, "thermometer"),
                        tile(.thermal, "flame"),
                    ], tinted: true))
            add(chart("处理器负载", [.cpu, .gpu], unitControl: true))
            if s[.temperature] != nil || s[.gpuTemperature] != nil {
                add(chart("传感器温度", [.temperature, .gpuTemperature]))
            } else {
                add(UI.note("此设备未提供可用的芯片温度读数。热状态由 macOS 提供，硬盘温度见硬盘日记。"))
            }
            if s[.fan] != nil { add(chart("风扇转速", [.fan])) }
            processTable(.cpu)
        case .memory:
            add(
                UI.grid(
                    [
                        tile(.memory, "memorychip"), tile(.compressed, "arrow.down.right.and.arrow.up.left"),
                        tile(.pressure, "gauge"), tile(.swap, "arrow.triangle.2.circlepath"),
                        tile(.swapIn, "arrow.down.circle"), tile(.swapOut, "arrow.up.circle"),
                    ], tinted: true))
            add(chart("内存与 Swap 占用", [.memory, .compressed, .swap], unitControl: true))
            add(chart("内存交换与磁盘写入", [.swapIn, .swapOut, .write]))
            add(
                UI.card([
                    UI.details([("内存峰值", s.text(.memoryPeak)), ("Swap 峰值", s.text(.swapPeak))]),
                    UI.note("换入、换出按虚拟内存页折算。内存页可能被压缩，不宜与磁盘字节相加。"),
                ]))
            processTable(.memoryPeak)
        case .network:
            let sum = s[.down].map { Fmt.bytes($0 + s.n(.up)) } ?? "—"
            add(
                UI.grid(
                    [tile(.down, "arrow.down.circle"), tile(.up, "arrow.up.circle"), ("合计", sum, "network")],
                    tinted: true))
            add(chart("网络流量", [.down, .up], unitControl: true))
            processTable(.down)
            add(UI.note("整机取物理网络接口增量，应用取 nettop 的进程增量。短时连接可能遗漏，未记录网址或通信内容。"))
        case .battery:
            guard s[.level] != nil else {
                add(UI.empty("未检测到内置电池或所选时间没有电池记录。连接电源的台式 Mac 可继续记录其他模块。", icon: "battery.0"))
                return
            }
            add(
                UI.grid(
                    [
                        tile(.level, "battery.75"), tile(.health, "heart"), tile(.cycles, "repeat"),
                        tile(.charges, "bolt"), tile(.charging, "powerplug"), tile(.awake, "clock"),
                    ], tinted: true))
            add(chart("电量与电池健康", [.level, .health], unitControl: true))
            add(chart("充电次数", [.charges]))
            add(UI.note("健康度按满充容量和设计容量估算。开始充电次数按记录期间观察到的状态变化统计。"))
        default: break
        }
    }
}
