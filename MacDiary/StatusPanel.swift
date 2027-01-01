import AppKit

// A single hairline groups related controls without adding another material.
private final class PanelOutline: NSView {
    private let radius: CGFloat?
    init(_ content: NSView, inset: CGFloat, radius: CGFloat? = nil) {
        self.radius = radius
        super.init(frame: .zero)
        content.pin(in: self, inset: inset)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let corner = radius ?? rect.height / 2
        NSColor.separatorColor.setStroke()
        NSBezierPath(roundedRect: rect, xRadius: corner, yRadius: corner).stroke()
    }
}

private final class PanelGauge: NSView {
    let color: NSColor
    var fraction: Double? { didSet { needsDisplay = true } }

    init(_ symbol: String, color: NSColor) {
        self.color = color
        super.init(frame: .zero)
        fixed(42, 42)
        UI.icon(symbol, 16, color: color).pin(in: self, inset: 11)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        RatioRing.drawRing(in: bounds, fraction: fraction ?? 0, color: fraction == nil ? .secondaryLabelColor : color)
    }
}

// Keep keyboard activation and accessibility on real buttons, including the icon tiles.
final class PanelButton: NSButton {
    private var statusTint: NSColor?
    private var caption: NSTextField?
    private var glyph: NSImageView?
    private var hovering = false
    private var preview: StatusIconView?
    private var previewVisible = false
    private var run: () -> Void = {}

    convenience init(_ title: String, symbol: String? = nil, action: @escaping () -> Void) {
        self.init(frame: .zero)
        self.title = title
        isBordered = false
        bezelStyle = .regularSquare
        font = UI.Style.emphasis.font
        contentTintColor = .labelColor
        if let symbol {
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            imagePosition = .imageLeading
        }
        target = self
        self.action = #selector(runAction)
        run = action
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
    }
    // Align the hover background to the whole button regardless of the symbol.
    override var alignmentRectInsets: NSEdgeInsets { .init() }
    @objc private func runAction() {
        // AppKit flips state on click. Only select() and showStatus() should leave a button on.
        state = .off
        run()
        if window?.isVisible != true { highlightHover(false) }
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }
    override func mouseEntered(with event: NSEvent) { highlightHover(true) }
    override func mouseExited(with event: NSEvent) { highlightHover(false) }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { highlightHover(false) }
    }
    private func highlightHover(_ value: Bool) {
        guard hovering != value else { return }
        hovering = value
        needsDisplay = true
        updateRotation()
    }
    func showIcon(_ icon: StatusIcon) {
        let view = StatusIconView().fixed(20, 20)
        view.show(icon)
        addSubview(view)
        NSLayoutConstraint.activate([
            view.centerXAnchor.constraint(equalTo: centerXAnchor),
            view.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        preview = view
        setAccessibilityLabel(icon.title)
    }
    func setPreviewVisible(_ visible: Bool) {
        previewVisible = visible
        if !visible { highlightHover(false) }
        updateRotation()
    }
    private func updateRotation() {
        guard let preview else { return }
        let animate = previewVisible && (state == .on || hovering)
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        preview.rotate(period: animate ? 5 : nil)
    }
    // Keep the text baseline independent of each SF Symbol's optical bounds.
    func layoutContent(textWidth: CGFloat? = nil) {
        let icon = NSImageView().fixed(18, 18)
        icon.image = image
        icon.imageScaling = .scaleProportionallyDown
        icon.contentTintColor = contentTintColor
        let label = UI.label(title, .emphasis, color: contentTintColor)
        label.font = font
        label.alignment = .center
        if let textWidth { label.widthAnchor.constraint(greaterThanOrEqualToConstant: textWidth).isActive = true }
        for item in [icon, label] {
            item.translatesAutoresizingMaskIntoConstraints = false
            item.setAccessibilityElement(false)
            addSubview(item)
        }
        let gap: CGFloat = 6
        NSLayoutConstraint.activate([
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: gap),
            label.centerXAnchor.constraint(equalTo: centerXAnchor, constant: (18 + gap) / 2),
        ])
        glyph = icon
        caption = label
    }

    func layoutHeader(padding: CGFloat, symbol: String, size: CGFloat, style: UI.Style, symbolOffset: CGFloat = 0) {
        let label = UI.label(title, style)
        let icon = UI.icon(symbol, size, color: .secondaryLabelColor)
        label.setAccessibilityElement(false)
        label.isHidden = title.isEmpty
        for item in [label, icon] {
            item.translatesAutoresizingMaskIntoConstraints = false
            addSubview(item)
        }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: padding),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 3),
            icon.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -padding),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor, constant: symbolOffset),
        ])
        caption = label
        glyph = icon
    }

    func setNotice(_ message: String?, hint: String) {
        title = message ?? ""
        caption?.stringValue = title
        caption?.isHidden = message == nil
        caption?.textColor = .labelColor
        glyph?.image = NSImage(systemSymbolName: message == nil ? "bell" : "bell.badge.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        glyph?.contentTintColor = message == nil ? .secondaryLabelColor : .systemOrange
        toolTip = hint
        setAccessibilityLabel(hint)
    }

    func select(_ selected: Bool) {
        state = selected ? .on : .off
        contentTintColor = selected ? .controlAccentColor : .labelColor
        preview?.tint = contentTintColor
        updateRotation()
    }
    func showStatus(_ text: String, symbol: String, color: NSColor, active: Bool, hint: String) {
        title = text
        state = active ? .on : .off
        statusTint = color
        caption?.stringValue = text
        glyph?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))
        glyph?.contentTintColor = color
        toolTip = hint
        setAccessibilityLabel(text)
        setAccessibilityHelp(hint)
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let radius = rect.height / 2
        let capsule = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        if let statusTint {
            statusTint.withAlphaComponent(statusTint == .secondaryLabelColor ? 0.08 : 0.14).setFill()
            capsule.fill()
        } else if state == .on {
            NSColor.controlAccentColor.withAlphaComponent(0.18).setFill()
            capsule.fill()
        }
        if (hovering || isHighlighted) && isEnabled {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.13 : 0.07).setFill()
            capsule.fill()
        }
        if let statusTint {
            statusTint.withAlphaComponent(statusTint == .secondaryLabelColor ? 0.2 : 0.4).setStroke()
            capsule.stroke()
        } else if state == .on {
            NSColor.controlAccentColor.withAlphaComponent(0.38).setStroke()
            capsule.stroke()
        }
        if caption == nil && preview == nil { super.draw(dirtyRect) }
    }
}

final class StatusPanel: NSViewController {
    private weak var application: Application?
    private let cpuRing = PanelGauge("cpu", color: .systemBlue)
    private let memoryRing = PanelGauge("memorychip", color: .systemTeal)
    private let cpu = UI.label("—", .smallNumber)
    private let memory = UI.label("—", .smallNumber)
    private let upload = UI.label("—", .amount)
    private let download = UI.label("—", .amount)
    private let read = UI.label("—", .amount)
    private let write = UI.label("—", .amount)
    private(set) lazy var notice = PanelButton("") { [weak self] in
        guard let application = self?.application else { return }
        if application.recorder.failure != nil { application.settings() } else { application.showEvents() }
    }
    private(set) lazy var open = PanelButton("MacDiary") {
        [weak self] in self?.application?.openWindow()
    }
    private(set) lazy var recording = PanelButton("") { [weak self] in self?.application?.recorder.togglePause() }
    private(set) lazy var sleep = PanelButton("") { [weak self] in self?.application?.toggleSleepPrevention() }
    private(set) var metrics: [StatusMetric: PanelButton] = [:]
    private(set) var icons: [StatusIcon: PanelButton] = [:]

    init(application: Application) {
        self.application = application
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let padding: CGFloat = 10
        let margin: CGFloat = 16
        let bodyWidth: CGFloat = 320
        let commandWidth = bodyWidth + 2 * padding
        // The arrow's visible strokes sit above the centre of its SF Symbol frame.
        open.layoutHeader(padding: padding, symbol: "arrow.up.right", size: 11, style: .heading, symbolOffset: 2)
        open.toolTip = "打开 MacDiary"
        open.setAccessibilityLabel("打开 MacDiary")
        open.keyEquivalent = "o"
        notice.layoutHeader(padding: padding, symbol: "bell", size: 14, style: .caption)
        notice.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        notice.widthAnchor.constraint(lessThanOrEqualToConstant: 210).isActive = true
        let header = UI.row([open.fixed(102, 34), UI.space(), notice.fixed(nil, 34)], gap: 0)

        func gauge(_ title: String, _ ring: PanelGauge, _ value: NSTextField) -> NSView {
            value.font = .monospacedDigitSystemFont(ofSize: 18, weight: .semibold)
            return UI.row([ring, UI.column([UI.label(title, .caption), value], gap: 1)], gap: 9)
        }
        func rate(_ symbol: String, _ title: String, _ value: NSTextField, _ color: NSColor) -> NSView {
            value.alignment = .right
            let label = UI.label(title, .caption)
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
            return UI.row([UI.icon(symbol, 12, color: color), label, value], gap: 3)
        }
        let disk = UI.row([rate("arrow.up.doc", "读取", read, .secondaryLabelColor),
                           rate("arrow.down.doc", "写入", write, .secondaryLabelColor)], gap: 20, equal: true)
        disk.toolTip = "最近一次日记采样期间的平均磁盘读写速度"
        let stats = UI.column([
            UI.row([gauge("CPU 使用率", cpuRing, cpu), gauge("已用内存", memoryRing, memory)], gap: 20, equal: true),
            UI.divider(),
            UI.row([rate("arrow.up.circle.fill", "上传", upload, .systemBlue),
                    rate("arrow.down.circle.fill", "下载", download, .systemTeal)], gap: 20, equal: true),
            disk,
        ], gap: 10)
        recording.layoutContent(textWidth: 44)
        sleep.layoutContent(textWidth: 70)
        let controls = UI.row([recording.fixed(nil, 42), sleep.fixed(nil, 42)], gap: 10, equal: true)

        let choices = StatusMetric.allCases.map { metric in
            let button = PanelButton(metric.shortTitle) { [weak application] in
                application?.customize { $0.statusMetric = metric }
            }
            button.font = .systemFont(ofSize: 12, weight: .medium)
            button.setAccessibilityLabel(metric.title)
            metrics[metric] = button
            return button.fixed(nil, 29)
        }
        let symbols = StatusIcon.allCases.map { icon in
            let button = PanelButton("") { [weak application] in
                application?.customize { $0.statusIcon = icon }
            }
            button.showIcon(icon)
            icons[icon] = button
            return button.fixed(nil, 34)
        }
        func picker(_ title: String, _ buttons: [NSView]) -> NSView {
            let strip = PanelOutline(UI.row(buttons, gap: 2, equal: true), inset: 3)
            return UI.column([UI.label(title, .caption), strip], gap: 5)
        }
        let settings = PanelButton("设置…", symbol: "gearshape") { [weak application] in application?.settings() }
        let quit = PanelButton("退出 MacDiary", symbol: "power") { [weak application] in application?.quit() }
        settings.keyEquivalent = ","
        quit.keyEquivalent = "q"
        settings.layoutContent()
        quit.layoutContent()
        let footer = UI.row([settings.fixed(88, 34), UI.space(), quit.fixed(136, 34)])
        let body = UI.column([
            PanelOutline(stats, inset: 12, radius: 16), controls,
            picker("菜单栏显示", choices), picker("旋转图标", symbols), UI.divider(),
        ], gap: 12)
        let content = NSStackView(views: [
            header.fixed(commandWidth), body.fixed(bodyWidth), footer.fixed(commandWidth),
        ])
        content.orientation = .vertical
        content.alignment = .centerX
        content.spacing = 8
        // The popover supplies the only glass surface. Let hover targets extend into the margin.
        view = NSView()
        content.pin(in: view, inset: margin - padding)
    }

    func updateNotice(warning: String?, failure: String?) {
        if let failure {
            notice.setNotice("数据库不可用", hint: "检查设置 · " + failure)
        } else {
            notice.setNotice(warning, hint: warning.map { "查看提醒 · " + $0 } ?? "查看事件日记")
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        for button in icons.values { button.setPreviewVisible(true) }
    }
    override func viewDidDisappear() {
        super.viewDidDisappear()
        for button in icons.values { button.setPreviewVisible(false) }
    }

    func update(_ recorder: Recorder, preventingSleep: Bool) {
        let prefs = recorder.preferences
        if recorder.paused {
            recording.showStatus("已暂停", symbol: "pause.fill", color: .systemOrange,
                                 active: false, hint: "继续记录")
        } else if recorder.failure != nil {
            recording.showStatus("记录异常", symbol: "exclamationmark.triangle", color: .systemRed,
                                 active: true, hint: "暂停记录")
        } else {
            recording.showStatus("记录中", symbol: "circle.fill", color: .systemGreen,
                                 active: true, hint: "暂停记录")
        }
        if preventingSleep {
            sleep.showStatus("已阻止休眠", symbol: "sun.max.fill", color: .systemBlue,
                             active: true, hint: "恢复自动休眠")
        } else {
            sleep.showStatus("可自动休眠", symbol: "moon.zzz.fill", color: .secondaryLabelColor,
                             active: false, hint: "阻止电脑因闲置而休眠，屏幕仍可正常熄灭")
        }
        updateNotice(warning: recorder.warning?.title, failure: recorder.failure)
        for (metric, button) in metrics {
            button.select(prefs.statusMetric == metric)
            button.isEnabled = metric.available(in: prefs.enabled)
            button.toolTip = metric.title(in: prefs.enabled)
        }
        for (icon, button) in icons {
            button.select(prefs.statusIcon == icon)
        }
        let values = recorder.latest?.stats ?? Values()
        let duration = values[.sampleSpan] ?? values.n(.awake)
        func diskRate(_ metric: Metric) -> String {
            guard !recorder.paused, prefs.enabled.contains(.disks), duration > 0,
                let bytes = values[metric] else { return "—" }
            return StatusSample.rate(bytes / duration)
        }
        read.stringValue = diskRate(.read)
        write.stringValue = diskRate(.write)
    }

    func display(_ reading: StatusMeter.Reading) {
        cpu.stringValue = reading.cpu.map { Fmt.number($0) + "%" } ?? "—"
        cpuRing.fraction = RatioRing.share(reading.cpu, of: 100)
        memory.stringValue = reading.memory.map(StatusSample.capacity) ?? "—"
        memoryRing.fraction = RatioRing.share(reading.memory, of: Double(ProcessInfo.processInfo.physicalMemory))
        upload.stringValue = reading.rates.map { StatusSample.rate($0.up) } ?? "—"
        download.stringValue = reading.rates.map { StatusSample.rate($0.down) } ?? "—"
    }
}

private extension StatusMetric {
    var shortTitle: String {
        switch self {
        case .network: return "网速"
        case .cpu: return "CPU"
        case .memory: return "内存"
        case .storage: return "可用空间"
        case .icon: return "仅图标"
        }
    }
}
