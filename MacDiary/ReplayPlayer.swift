import AppKit

/// One step is one stored sample. Never interpolate activity across sleep or gaps.
final class ReplayPlayer: NSView {
    private let sky = ReplaySky()
    private let day = UI.label("", .heading, color: .white)
    private let clock = UI.label("", .number, color: .white)
    private let activity = UI.label("", .title, color: .white)
    private let context = UI.label("", .heading, color: .white)
    private let position = UI.label("", .timestamp, color: .secondaryLabelColor)
    private let previous = ActionButton("", icon: "backward.end.fill") {}
    private let play = ActionButton("", icon: "play.circle.fill") {}
    private let next = ActionButton("", icon: "forward.end.fill") {}
    private let slider = NSSlider()
    private var timer: Timer?
    private var delay = 1.5
    private var expandedHeight: NSLayoutConstraint?
    private var pendingDetails: ((NSStackView) -> Void)?
    private var loaded = false
    var isImmersive: Bool { expandedHeight != nil }
    private let count: Int
    private(set) var index: Int
    private(set) var isPlaying = false
    let source = UI.label("", .caption)
    let details = UI.column([], gap: UI.Space.section)
    var onSelect: ((Int) -> Void)?

    init(rows: [Frame], index: Int) {
        self.count = rows.count
        self.index = index
        super.init(frame: .zero)
        clock.font = .monospacedDigitSystemFont(ofSize: 46, weight: .semibold)
        let text = UI.column([day, clock, activity, context], gap: UI.Space.tight)
        context.isHidden = true
        text.translatesAutoresizingMaskIntoConstraints = false
        sky.addSubview(text)
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: sky.leadingAnchor, constant: UI.Space.page),
            text.widthAnchor.constraint(equalTo: sky.widthAnchor, multiplier: 0.64),
            text.centerYAnchor.constraint(equalTo: sky.centerYAnchor),
        ])
        let standard = sky.heightAnchor.constraint(equalToConstant: 164)
        standard.priority = .init(100)
        standard.isActive = true
        sky.heightAnchor.constraint(greaterThanOrEqualToConstant: 164).isActive = true
        let footer = NSView()
        playbackControls(rows).pin(in: footer, inset: UI.Space.section)
        let surface = Surface()
        for child in [sky, footer] {
            child.translatesAutoresizingMaskIntoConstraints = false
            surface.addSubview(child)
            child.leadingAnchor.constraint(equalTo: surface.leadingAnchor).isActive = true
            child.trailingAnchor.constraint(equalTo: surface.trailingAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            sky.topAnchor.constraint(equalTo: surface.topAnchor),
            sky.bottomAnchor.constraint(equalTo: footer.topAnchor),
            footer.bottomAnchor.constraint(equalTo: surface.bottomAnchor),
        ])
        surface.pin(in: self)
        updateControls()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func playbackControls(_ rows: [Frame]) -> NSView {
        guard count > 1 else {
            return UI.row([source, UI.space(), UI.label("仅有一条记录", .caption)]).fixed(nil, 24)
        }
        slider.minValue = 0
        slider.maxValue = Double(count - 1)
        slider.isContinuous = true
        slider.target = self
        slider.action = #selector(scrub)
        slider.setAccessibilityLabel("采样时间")
        let format = Calendar.current.isDate(rows[0].date, inSameDayAs: rows[count - 1].date)
            ? "HH:mm:ss" : "yy/MM/dd HH:mm"
        func endpoint(_ i: Int, _ hint: String) -> NSButton {
            let date = Fmt.date(rows[i].date, format)
            let button = ActionButton(date) { [weak self] in self?.seek(i) }
            button.isBordered = false
            button.font = UI.Style.timestamp.font
            button.contentTintColor = .secondaryLabelColor
            button.toolTip = hint
            button.setAccessibilityLabel(hint + " " + date)
            return button
        }
        let timeline = UI.row([endpoint(0, "最早的采样"), slider, endpoint(count - 1, "最近的采样")], gap: UI.Space.row)
        previous.actionBlock = { [weak self] in
            guard let self else { return }
            self.seek(self.index - 1)
        }
        next.actionBlock = { [weak self] in
            guard let self else { return }
            self.seek(self.index + 1)
        }
        play.actionBlock = { [weak self] in self?.togglePlayback() }
        for (button, hint) in [(previous, "上一次采样"), (next, "下一次采样")] {
            button.isBordered = false
            button.fixed(28, 28)
            button.toolTip = hint
            button.setAccessibilityLabel(hint)
        }
        play.isBordered = false
        play.imageScaling = .scaleProportionallyDown
        play.contentTintColor = .systemBlue
        play.fixed(36, 36)
        play.keyEquivalent = " "
        play.keyEquivalentModifierMask = []
        let speed = Choice(["1×", "2×", "4×"]) { [weak self] i in
            guard let self else { return }
            self.delay = 1.5 / [1.0, 2, 4][i]
            if self.timer != nil { self.schedule() }
        }
        speed.setAccessibilityLabel("播放速度")
        speed.toolTip = "按采样顺序播放，原速每 1.5 秒显示一条"
        let transport = UI.row([previous, play, next], gap: UI.Space.row)
        let counter = UI.row([UI.space(), position, speed], gap: UI.Space.row)
        let controls = UI.row([source, transport, counter], gap: UI.Space.section)
        source.widthAnchor.constraint(equalTo: counter.widthAnchor).isActive = true
        return UI.column([timeline.fixed(nil, 24), controls.fixed(nil, 36)], gap: UI.Space.small)
    }

    // While immersed, keep only the latest sample and skip building hidden tables.
    func populateDetails(_ build: @escaping (NSStackView) -> Void) {
        if isImmersive { pendingDetails = build } else { build(details) }
    }

    func toggleImmersion(in viewport: NSLayoutGuide, inset: CGFloat) {
        if let expandedHeight {
            expandedHeight.isActive = false
            self.expandedHeight = nil
            pendingDetails?(details)
            pendingDetails = nil
        } else {
            let height = heightAnchor.constraint(equalTo: viewport.heightAnchor, constant: -inset)
            height.priority = .defaultHigh
            height.isActive = true
            expandedHeight = height
        }
        day.font = isImmersive ? UI.Style.title.font : UI.Style.heading.font
        clock.font = .monospacedDigitSystemFont(ofSize: isImmersive ? 72 : 46, weight: .semibold)
        context.isHidden = !isImmersive || context.stringValue.isEmpty
    }

    private func updateControls() {
        slider.doubleValue = Double(index)
        previous.isEnabled = index > 0
        next.isEnabled = index < count - 1
        position.stringValue = "\(index + 1) / \(count)"
        let hint = isPlaying ? "暂停" : index == count - 1 ? "从头播放" : "播放"
        let symbol = isPlaying ? "pause.circle.fill" : "play.circle.fill"
        play.image = NSImage(systemSymbolName: symbol, accessibilityDescription: hint)?
            .withSymbolConfiguration(.init(pointSize: 30, weight: .medium))
        play.toolTip = hint + "（空格）"
        play.setAccessibilityLabel(hint)
    }
    @objc private func scrub() {
        seek(Int(slider.doubleValue.rounded()))
    }
    private func seek(_ value: Int) {
        pause()
        move(to: value)
    }
    private func move(to value: Int) {
        guard value >= 0, value < count, value != index else { return }
        loaded = false
        index = value
        updateControls()
        onSelect?(index)
    }
    private func togglePlayback() {
        if isPlaying {
            pause()
            return
        }
        guard count > 1, onSelect != nil else { return }
        isPlaying = true
        if index == count - 1 {
            move(to: 0)
        } else {
            updateControls()
            if loaded { schedule() }
        }
    }
    func pause() {
        guard isPlaying else { return }
        timer?.invalidate()
        timer = nil
        isPlaying = false
        updateControls()
    }
    // Don't queue up reads on a slow disk. Each successful render arms just one step.
    private func schedule() {
        timer?.invalidate()
        guard isPlaying else { return }
        if index == count - 1 {
            pause()
            return
        }
        timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            guard let self, self.isPlaying else { return }
            self.timer = nil
            self.move(to: self.index + 1)
        }
    }

    func display(_ frame: Frame, origin: String, apps: [String: AppUsage]) {
        loaded = true
        play.isEnabled = true
        let date = frame.date
        sky.setTime(date)
        day.stringValue = Fmt.date(date, "yyyy 年 M 月 d 日  EEEE")
        clock.stringValue = Fmt.date(date, "HH:mm:ss")
        slider.setAccessibilityValue(Fmt.date(date, "yyyy/MM/dd HH:mm:ss"))
        source.stringValue = origin
        source.toolTip = origin
        var facts = [String]()
        if let app = apps.values.filter({ $0.stats.n(.foreground) > 0 }).max(by: {
            let a = $0.stats.n(.foreground), b = $1.stats.n(.foreground)
            return a == b ? $0.name > $1.name : a < b
        }) {
            facts.append(app.name + " 前台 " + app.stats.text(.foreground))
        } else if let active = frame.stats[.active] {
            facts.append(active == 0 ? "没有活跃操作" : "活跃 " + Fmt.time(active))
        }
        if let keys = frame.stats[.keys] { facts.append("按键 " + Fmt.number(keys) + " 次") }
        if let clicks = frame.stats[.clicks] { facts.append("点击 " + Fmt.number(clicks) + " 次") }
        if facts.isEmpty, !apps.isEmpty { facts.append("记录到 \(apps.count) 个应用与进程组") }
        activity.stringValue = facts.isEmpty ? origin : facts.joined(separator: "   ·   ")
        activity.toolTip = activity.stringValue
        var readings = [String]()
        if let cpu = frame.stats[.cpu] { readings.append("CPU " + Metric.cpu.format(cpu)) }
        if let memory = frame.stats[.memory] { readings.append("内存 " + Fmt.bytes(memory)) }
        if let write = frame.stats[.write] { readings.append("写入 " + Fmt.bytes(write)) }
        context.stringValue = readings.joined(separator: "   ·   ")
        context.isHidden = !isImmersive || readings.isEmpty
        schedule()
    }
    func showError(_ error: Error) {
        pause()
        pendingDetails = nil
        play.isEnabled = false
        source.stringValue = "读取失败"
        source.toolTip = error.localizedDescription
        day.stringValue = ""
        clock.stringValue = "—"
        context.stringValue = ""
        context.isHidden = true
        activity.stringValue = error.localizedDescription
        activity.toolTip = activity.stringValue
    }
}

/// A local-time illustration, independent of the machine's actual location or weather.
private final class ReplaySky: NSView {
    private var hour = 0.0
    func setTime(_ date: Date) {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        hour = Double(parts.hour ?? 0) + Double(parts.minute ?? 0) / 60
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let w = bounds.width, h = bounds.height
        guard w > 0, h > 0 else { return }
        let clip = NSBezierPath(roundedRect: bounds, xRadius: UI.Radius.card, yRadius: UI.Radius.card)
        clip.appendRect(NSRect(x: 0, y: 0, width: w, height: UI.Radius.card))
        clip.addClip()

        let sun = sin((hour - 6) * .pi / 12)
        let daylight = CGFloat(min(1, max(0, 0.5 + sun * 1.7)))
        let twilight = CGFloat(max(0, 1 - abs(sun) * 2.2))
        func shade(_ night: Int, _ day: Int, _ dusk: Int) -> NSColor {
            func color(_ hex: Int) -> NSColor {
                NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                        blue: CGFloat(hex & 255) / 255, alpha: 1)
            }
            return color(night).blended(withFraction: daylight, of: color(day))!
                .blended(withFraction: twilight, of: color(dusk))!
        }
        let top = shade(0x101932, 0x2678c3, 0x584d91)
        let horizon = shade(0x5e71a7, 0xc5e8fa, 0xffaf7a)
        NSGradient(starting: horizon, ending: top)?.draw(in: bounds, angle: 90)
        let stars = max(0, min(1, -sun * 3))
        if stars > 0 {
            for i in 1...74 {
                let x = CGFloat((i * 173) % 317) / 317 * w
                let y = (0.25 + CGFloat((i * i * 31) % 211) / 282) * h
                let size = CGFloat(1 + i % 4) * 0.45
                NSColor.white.withAlphaComponent(stars * size / 2.3).setFill()
                NSBezierPath(ovalIn: NSRect(x: x, y: y, width: size, height: size)).fill()
            }
        }
        let center = NSPoint(x: w * (0.81 - 0.09 * cos((hour - 6) * .pi / 12)), y: h * (0.44 + 0.26 * abs(sun)))
        let light = shade(0xe2eeff, 0xfffcec, 0xffe0b1)
        let radius = min(w * 0.06, h * 0.098)
        NSGradient(starting: light.withAlphaComponent(0.42), ending: light.withAlphaComponent(0))?
            .draw(fromCenter: center, radius: radius, toCenter: center, radius: radius * 5.5, options: [])
        light.setFill()
        NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius)).fill()

        // Layered ridgelines. Keep the silhouette stable while the light moves.
        let hills: [(NSColor, [CGFloat])] = [
            (shade(0x414f81, 0x75add5, 0xb07587), [0.48, 0.58, 0.44, 0.53, 0.30, 0.45, 0.51, 0.35, 0.29, 0.39, 0.51]),
            (shade(0x2b3964, 0x4481b3, 0x81547b), [0.43, 0.32, 0.33, 0.27, 0.44, 0.36, 0.22, 0.28, 0.17, 0.31, 0.45]),
            (shade(0x182440, 0x24597f, 0x403861), [0.35, 0.24, 0.29, 0.12, 0.25, 0.17, 0.23, 0.13, 0.09, 0.21, 0.24]),
        ]
        for (layer, hill) in hills.enumerated() {
            let (color, ridge) = hill
            let path = NSBezierPath()
            path.move(to: .zero)
            for step in 0...360 {
                let x = Double(step) / 36
                let i = min(9, Int(x))
                let t = x - Double(i)
                let base = ridge[i] * (1 - t) + ridge[i + 1] * t
                let roughness = sin(x * 12 + Double(layer)) * 0.012 + sin(x * 37) * 0.006 + cos(x * 85) * 0.004
                path.line(to: NSPoint(x: w * x / 10, y: h * (base + roughness)))
            }
            path.line(to: NSPoint(x: w, y: 0))
            path.close()
            let base = color.blended(withFraction: layer == 2 ? 0.18 : 0.03, of: .black) ?? color
            NSGradient(starting: base, ending: color)?.draw(in: path, angle: 90)
        }
        let ink = NSColor(srgbRed: 0.035, green: 0.085, blue: 0.17, alpha: 1)
        NSGradient(colors: [ink.withAlphaComponent(0.72), ink.withAlphaComponent(0.43), ink.withAlphaComponent(0)])?
            .draw(in: NSRect(x: 0, y: 0, width: w * 0.77, height: h), angle: 0)
    }
}
