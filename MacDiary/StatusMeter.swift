import AppKit
import QuartzCore

struct StatusSample {
    let time: TimeInterval
    let system: MDSystem
    var links: [String: MDNetwork]

    static func read(cpu: Bool, memory: Bool, network: Bool) -> StatusSample {
        let system = MDReadSystem(cpu, memory)
        let links = network ? MDNetwork.interfaces() : [:]
        return StatusSample(time: ProcessInfo.processInfo.systemUptime, system: system, links: links)
    }

    func speeds(since old: StatusSample) -> (up: Double, down: Double)? {
        let elapsed = time - old.time
        guard elapsed > 0 else { return nil }
        var up = 0.0, down = 0.0
        var matched = false
        for (name, link) in links {
            // A newly connected interface may already have a large lifetime byte count.
            guard let before = old.links[name] else { continue }
            matched = true
            if link.up >= before.up { up += Double(link.up - before.up) }
            if link.down >= before.down { down += Double(link.down - before.down) }
        }
        return matched ? (up / elapsed, down / elapsed) : nil
    }

    static func rate(_ bytes: Double) -> String { capacity(bytes) + "/s" }

    static func capacity(_ bytes: Double) -> String {
        let units = ["B", "KB", "MB", "GB", "TB", "PB"]
        var value = bytes
        var index = 0
        while value.rounded() >= 1000 && index < units.count - 1 {
            index += 1
            value /= 1000
        }
        let digits = index > 0 && value < 99.95 ? "%.1f" : "%.0f"
        return String(format: digits, value) + " " + units[index]
    }
}

extension StatusIcon {
    func rotationPeriod(cpu: Double) -> TimeInterval {
        // Core Animation runs between CPU samples. Even at 24 fps, advance
        // less than half a tooth on the eight-tooth gear to avoid aliasing.
        let peak = self == .gear ? 1.35 : 3.6
        let idle = 1.0 / 24
        let fraction = min(100, max(0, cpu)) / 100
        let turnsPerSecond = idle + (peak - idle) * fraction * sqrt(fraction)
        return 1 / turnsPerSecond
    }
}

final class StatusIconView: NSView {
    // AppKit positions the view's backing layer by its corner. Own the rotating
    // layer so its anchor stays at the centre even when the menu bar relayouts.
    private let fixed = CALayer()
    private let rotor = CALayer()
    var tint: NSColor? {
        didSet { if tint != oldValue { needsDisplay = true } }
    }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(false)
        wantsLayer = true
        layer?.allowsGroupOpacity = true
        for part in [rotor, fixed] {
            part.frame = bounds
            let mask = CALayer()
            mask.frame = part.bounds
            mask.minificationFilter = .trilinear
            part.mask = mask
            layer?.addSublayer(part)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ icon: StatusIcon) {
        // Swap both masks together without restarting the rotation.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        func mask(_ part: StatusIcon.Part) -> CGImage? {
            icon.image(size: 60, part: part).cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        fixed.mask?.contents = mask(.fixed)
        rotor.mask?.contents = mask(.rotating)
        CATransaction.commit()
    }

    override var wantsUpdateLayer: Bool { true }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
    override func updateLayer() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Apply translucent panel tints once, including where the two parts overlap.
        let ink = (tint ?? (dark ? NSColor.white : .black)).cgColor
        layer?.opacity = Float(ink.alpha)
        let color = ink.alpha < 1 ? ink.copy(alpha: 1) : ink
        fixed.backgroundColor = color
        rotor.backgroundColor = color
        CATransaction.commit()
    }

    // Leave the whole status item, including the spinning symbol, to the status button.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func rotate(period: TimeInterval?) {
        guard let period else {
            rotor.removeAnimation(forKey: "spin")
            return
        }
        let speed = Float(1 / period)
        let starting = rotor.animation(forKey: "spin") == nil
        guard starting || rotor.speed != speed, let parent = rotor.superlayer else { return }

        // Keep a single animation running. Rebase the layer clock at the same
        // instant in both time spaces so speed changes never reset the phase.
        let now = CACurrentMediaTime()
        let phase = starting ? 0 : rotor.convertTime(now, from: nil)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rotor.beginTime = parent.convertTime(now, from: nil)
        rotor.timeOffset = phase
        rotor.speed = speed
        if starting {
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0
            spin.toValue = -2 * CGFloat.pi
            spin.duration = 1
            spin.repeatCount = .infinity
            spin.timingFunction = CAMediaTimingFunction(name: .linear)
            rotor.add(spin, forKey: "spin")
        }
        CATransaction.commit()
    }
}

final class StatusMeter {
    private let status: NSStatusItem
    private let iconView = StatusIconView()
    private var icon: StatusIcon?
    private var warning = false
    private let center: NSLayoutConstraint
    private let queue = DispatchQueue(label: "MacDiary.menu", qos: .utility)
    private var timer: Timer?
    private var previous: StatusSample?
    private var metric = StatusMetric.icon
    private var rotates = false
    private var storagePoll = ProbeSchedule()
    private var paused = false
    private var away = false
    struct Reading {
        var cpu: Double?
        var memory: Double?
        var rates: (up: Double, down: Double)?
    }
    var onReading: ((Reading) -> Void)?
    private var reading = Reading()
    private var panelVisible = false
    private var enabled = Set<Section>()
    private var rows = (top: "—", bottom: "—")
    private var size: NSSize { NSSize(width: metric == .network ? 70 : 62, height: 20) }

    init?(status: NSStatusItem) {
        guard let button = status.button else { return nil }
        self.status = status
        button.addSubview(iconView)
        center = iconView.centerXAnchor.constraint(equalTo: button.centerXAnchor)
        NSLayoutConstraint.activate([
            center, iconView.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 20), iconView.heightAnchor.constraint(equalToConstant: 20),
        ])
        button.imageScaling = .scaleNone
        button.setAccessibilityLabel("MacDiary · Mac日记")
    }

    deinit { timer?.invalidate() }

    func update(_ recorder: Recorder) {
        warning = recorder.warning != nil || recorder.failure != nil
        let prefs = recorder.preferences
        let iconChanged = icon != prefs.statusIcon
        if iconChanged {
            icon = prefs.statusIcon
            iconView.show(prefs.statusIcon)
        }
        let selected = prefs.statusMetric.available(in: prefs.enabled) ? prefs.statusMetric : .icon
        let performance = prefs.enabled.contains(.performance)
        let modulesChanged = enabled != prefs.enabled
        enabled = prefs.enabled
        let reset = performance != rotates || paused != recorder.paused || (panelVisible && modulesChanged)
        if selected != metric || reset {
            metric = selected
            rotates = performance
            paused = recorder.paused
            restart(keepingReadings: panelVisible && !reset)
        } else {
            if iconChanged { updateRotation() }
            describe()
        }
    }

    func setPanelVisible(_ visible: Bool) {
        guard panelVisible != visible else { return }
        panelVisible = visible
        if visible { onReading?(reading) }
        schedule()
    }

    func setAway(_ value: Bool) {
        guard away != value else { return }
        away = value
        restart()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        previous = nil
        iconView.rotate(period: nil)
    }

    private func restart(keepingReadings: Bool = false) {
        // The panel already samples all visible metrics. Changing the menu bar
        // selection shouldn't blank the gauges or reset the rotating icon.
        if !keepingReadings {
            stop()
            reading = Reading()
            if panelVisible { onReading?(reading) }
        }
        storagePoll = ProbeSchedule()
        rows = textRows(space: "—")
        let showsText = metric != .icon && !paused
        status.length = showsText ? NSStatusItem.variableLength : NSStatusItem.squareLength
        center.constant = showsText ? (20 - size.width) / 2 : 0
        iconView.isHidden = paused
        status.button?.image = paused
            ? NSImage(systemSymbolName: "pause.circle", accessibilityDescription: "已暂停记录")
            : showsText ? readingImage() : nil
        describe()
        updateRotation()
        schedule()
    }

    private func updateRotation() {
        guard !paused, !away, rotates, let icon else { return }
        iconView.rotate(period: icon.rotationPeriod(cpu: reading.cpu ?? 0))
    }

    // Share one timer with the panel. Opening it preserves the current CPU and network baselines.
    private func schedule() {
        timer?.invalidate()
        timer = nil
        let memory = metric == .memory || (panelVisible && enabled.contains(.memory))
        let network = metric == .network || (panelVisible && enabled.contains(.network))
        if !network {
            reading.rates = nil
            previous?.links = [:]
        }
        if !memory { reading.memory = nil }
        guard !paused, !away, rotates || network || memory || metric == .storage else { return }
        let metric = self.metric, rotates = self.rotates
        let interval: TimeInterval = rotates || memory || network ? 1 : 15
        let timer = Timer(fire: Date(), interval: interval, repeats: true) { [weak self] timer in
            guard let self else { return }
            let readSpace = metric == .storage && self.storagePoll.due(at: Date(), every: 15, tolerance: 0.2)
            self.queue.async { [weak self, weak timer] in
                let sample = StatusSample.read(cpu: rotates, memory: memory, network: network)
                let space = readSpace ? Self.availableSpace() : nil
                DispatchQueue.main.async { [weak self, weak timer] in
                    // Discard reads still in flight when paused or switching metrics.
                    guard timer?.isValid == true else { return }
                    self?.display(sample, space: space)
                }
            }
        }
        timer.tolerance = 0.1
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private static func availableSpace() -> String {
        let root = URL(fileURLWithPath: "/")
        guard let bytes = try? root.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
            bytes >= 0 else { return "—" }
        return StatusSample.capacity(Double(bytes))
    }

    private func textRows(space: String? = nil) -> (top: String, bottom: String) {
        switch metric {
        case .network:
            guard let rates = reading.rates else { return ("—", "—") }
            return (StatusSample.rate(rates.up), StatusSample.rate(rates.down))
        case .cpu:
            return ("CPU", reading.cpu.map { Fmt.number($0) + "%" } ?? "—")
        case .memory:
            return ("已用内存", reading.memory.map(StatusSample.capacity) ?? "—")
        case .storage:
            return ("可用空间", space ?? rows.bottom)
        case .icon:
            return ("", "")
        }
    }

    private func display(_ sample: StatusSample, space: String?) {
        defer { previous = sample }
        if rotates, let previous {
            reading.cpu = sample.system.cpuLoad(since: previous.system)?.percent
            updateRotation()
        }
        reading.memory = sample.system.hasVM ? Double(sample.system.used) : nil
        reading.rates = previous.flatMap { sample.speeds(since: $0) }
        if panelVisible { onReading?(reading) }
        let next = textRows(space: space)
        if rows != next {
            rows = next
            status.button?.image = readingImage()
        }
        describe()
    }

    private func describe() {
        var lines = ["MacDiary · Mac日记"]
        if warning { lines.append("有提醒，请打开面板查看") }
        if paused {
            lines.append("已暂停记录")
        } else if metric == .network {
            lines += ["上传 \(rows.top)", "下载 \(rows.bottom)"]
        } else if metric != .icon {
            lines.append("\(metric.title) \(rows.bottom)")
        }
        status.button?.toolTip = lines.joined(separator: "\n")
        status.button?.setAccessibilityValue(lines.dropFirst().joined(separator: "，"))
    }

    private func readingImage() -> NSImage {
        // Template images follow the menu bar's appearance and selection highlight.
        let image = NSImage(size: size, flipped: false) { [rows, metric] rect in
            let font = NSFont.monospacedDigitSystemFont(ofSize: 7.5, weight: .medium)
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
            for (value, y, direction) in [(rows.top, CGFloat(15), CGFloat(1)), (rows.bottom, CGFloat(5), CGFloat(-1))] {
                let text = value as NSString
                let size = text.size(withAttributes: attributes)
                let x: CGFloat
                if metric == .network {
                    // Scale the original 9.5 pt arrow and stroke with the readout.
                    let scale = font.pointSize / 9.5
                    func point(_ dx: CGFloat, _ dy: CGFloat) -> NSPoint {
                        NSPoint(x: 26 + dx * scale, y: y + dy * scale * direction)
                    }
                    let arrow = NSBezierPath()
                    arrow.lineWidth = scale
                    arrow.lineCapStyle = .round
                    arrow.lineJoinStyle = .round
                    arrow.move(to: point(0, -3))
                    arrow.line(to: point(0, 3))
                    arrow.move(to: point(-2.5, 0.5))
                    arrow.line(to: point(0, 3))
                    arrow.line(to: point(2.5, 0.5))
                    NSColor.black.setStroke()
                    arrow.stroke()
                    x = rect.maxX - ceil(size.width)
                } else {
                    x = round((rect.maxX + 22 - size.width) / 2)
                }
                text.draw(at: NSPoint(x: x, y: y - ceil(size.height / 2)), withAttributes: attributes)
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
