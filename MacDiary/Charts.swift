import AppKit

extension UI {
    static func heatScale() -> NSView {
        let samples = (0...4).map { index in
            icon("square.fill", 10, color: index == 0 ? .labelColor.withAlphaComponent(0.08)
                 : .systemBlue.withAlphaComponent(0.13 + CGFloat(index) * 0.87 / 4))
        }
        return row([label("少", .caption), row(samples, gap: 0), label("多", .caption)], gap: Space.tight)
    }
}

private func caption(
    _ text: String, at point: NSPoint, size: CGFloat = UI.Style.axis.font.pointSize, color: NSColor = .secondaryLabelColor, centered: Bool = false
) {
    let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular), .foregroundColor: color,
    ]
    let width = centered ? (text as NSString).size(withAttributes: attributes).width / 2 : 0
    (text as NSString).draw(at: NSPoint(x: point.x - width, y: point.y), withAttributes: attributes)
}

final class Trend: NSView {
    struct Series {
        let title: String
        let metric: Metric
        let color: NSColor
        let samples: [Double?]
    }
    let dates: [Date]
    let series: [Series]
    var selected: ((Date) -> Void)?
    private var tracking: NSTrackingArea?
    private var hover: Int? { didSet { if hover != oldValue { needsDisplay = true } } }
    private var graph: NSRect {
        NSRect(x: 80, y: 28, width: max(0, bounds.width - 96), height: max(0, bounds.height - 44))
    }
    init(dates: [Date], series: [Series], height: CGFloat = 180) {
        self.dates = dates
        self.series = series
        super.init(frame: .zero)
        fixed(nil, height)
        setAccessibilityElement(true)
        setAccessibilityLabel(
            series.map { item in item.title + " 峰值 " + item.metric.format(item.samples.compactMap { $0 }.max()) }
                .joined(separator: "，"))
    }
    required init?(coder: NSCoder) { fatalError() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }
    // Four equal intervals with readable ticks, including small counts and percentages.
    static func axisMaximum(_ peak: Double, metric: Metric) -> Double {
        if peak <= 100 && (metric == .health || metric == .level) { return 100 }
        if peak <= 100 && peak >= 80 && (metric == .cpu || metric == .gpu) { return 100 }
        guard peak > 0 else { return 4 }
        let magnitude = pow(10.0, floor(log10(peak / 4)))
        let intervals = [1.0, 1.25, 1.5, 2, 2.5, 3, 4, 5, 6, 8, 10]
        let step = (intervals.first { $0 * magnitude * 4 >= peak } ?? 10) * magnitude
        switch metric {
        case .cpu, .gpu, .latency, .movement, .scroll, .iops, .readTime, .writeTime: return 4 * step
        default: return 4 * ceil(step)
        }
    }
    private func x(_ i: Int) -> CGFloat {
        guard dates.count > 1, let first = dates.first, let last = dates.last else { return graph.midX }
        return graph.minX + dates[i].timeIntervalSince(first) / max(1, last.timeIntervalSince(first)) * graph.width
    }
    override func resetCursorRects() {
        super.resetCursorRects()
        if selected != nil { addCursorRect(graph, cursor: .pointingHand) }
    }
    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard graph.insetBy(dx: -4, dy: -4).contains(point) else {
            hover = nil
            return
        }
        guard let first = dates.first, let last = dates.last, graph.width > 0 else { return }
        let fraction = (point.x - graph.minX) / graph.width
        let target = first.addingTimeInterval(fraction * max(1, last.timeIntervalSince(first)))
        hover = dates.nearest(to: target) { $0 }
    }
    override func mouseExited(with event: NSEvent) { hover = nil }
    override func mouseDown(with event: NSEvent) {
        mouseMoved(with: event)
        if let hover { selected?(dates[hover]) }
    }
    override func draw(_ dirtyRect: NSRect) {
        let plot = graph
        let allValues = series.flatMap { $0.samples.compactMap { $0 } }
        guard let peak = allValues.max(), let first = series.first, let start = dates.first, let end = dates.last,
            plot.width > 0
        else {
            caption("暂无可绘制的采样", at: NSPoint(x: bounds.midX, y: bounds.midY), size: 13, centered: true)
            return
        }
        let metric = first.metric
        let scale = Self.axisMaximum(peak, metric: metric)
        for i in 0...4 {
            let f = CGFloat(i) / 4
            let y = plot.minY + plot.height * f
            let path = NSBezierPath()
            path.move(to: NSPoint(x: plot.minX, y: y))
            path.line(to: NSPoint(x: plot.maxX, y: y))
            path.lineWidth = 1
            NSColor.labelColor.withAlphaComponent(i == 0 ? 0.14 : 0.065).setStroke()
            path.stroke()
            let text = metric.format(scale * f)
            let width = (text as NSString).size(withAttributes: [.font: UI.Style.axis.font]).width
            caption(text, at: NSPoint(x: max(0, plot.minX - width - UI.Space.row), y: y - 7))
        }
        let duration = end.timeIntervalSince(start)
        let format =
            duration < 600 ? "HH:mm:ss" : duration < 86400 ? "HH:mm" : (duration > 365 * 86400 ? "yy/M" : "M/d")
        let labels = min(dates.count, max(2, Int(plot.width / 86)))
        var lastX = -100.0
        for i in 0..<labels {
            let idx = Int(round(Double(i) * Double(dates.count - 1) / Double(max(1, labels - 1))))
            let pos = min(x(idx), bounds.width - 29)
            guard pos - lastX > 55 else { continue }
            caption(Fmt.date(dates[idx], format), at: NSPoint(x: pos, y: 1), centered: true)
            lastX = pos
        }
        for item in series {
            let path = NSBezierPath()
            var points = [NSPoint]()
            for i in dates.indices {
                guard let n = item.samples[i] else { continue }
                let p = NSPoint(x: x(i), y: plot.minY + max(0, n) / scale * plot.height)
                if points.isEmpty { path.move(to: p) } else { path.line(to: p) }
                points.append(p)
            }
            guard let a = points.first, let b = points.last else { continue }
            let area = path.copy() as! NSBezierPath
            area.line(to: NSPoint(x: b.x, y: plot.minY))
            area.line(to: NSPoint(x: a.x, y: plot.minY))
            area.close()
            NSGradient(starting: item.color.withAlphaComponent(0.015), ending: item.color.withAlphaComponent(0.22))?
                .draw(in: area, angle: 90)
            item.color.setStroke()
            path.lineJoinStyle = .round
            path.lineWidth = 2
            path.stroke()
            item.color.setFill()
            for p in points where points.count <= 32 || p == b {
                NSBezierPath(ovalIn: NSRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)).fill()
            }
        }
        if let i = hover {
            let pos = x(i)
            NSColor.secondaryLabelColor.setFill()
            NSRect(x: pos, y: plot.minY, width: 1, height: plot.height).fill()
            let box = NSRect(
                x: min(bounds.width - 192, max(0, pos - 94)), y: bounds.height - 36 - CGFloat(series.count) * 18,
                width: 190, height: 32 + CGFloat(series.count) * 18)
            NSColor.labelColor.withAlphaComponent(0.92).setFill()
            NSBezierPath(roundedRect: box, xRadius: UI.Radius.control, yRadius: UI.Radius.control).fill()
            caption(
                Fmt.date(dates[i], "M 月 d 日  HH:mm:ss"), at: .init(x: box.minX + 10, y: box.maxY - 21),
                color: .controlBackgroundColor)
            for (j, item) in series.enumerated() {
                caption(
                    item.title + "  " + item.metric.format(item.samples[i]),
                    at: .init(x: box.minX + 10, y: box.maxY - 40 - CGFloat(j) * 18), color: .controlBackgroundColor)
            }
        }
    }
}

final class KeyMap: NSView {
    private let counts: [String: Int]
    static let labels = Dictionary(uniqueKeysWithValues: rows.flatMap { $0 }.map { (UInt16($0.0), $0.1) })
    private static let rows: [[(Int, String, CGFloat)]] = [
        [
            (53, "esc", 1.3), (122, "F1", 1), (120, "F2", 1), (99, "F3", 1), (118, "F4", 1), (96, "F5", 1),
            (97, "F6", 1), (98, "F7", 1), (100, "F8", 1), (101, "F9", 1), (109, "F10", 1), (103, "F11", 1),
            (111, "F12", 1),
        ],
        [
            (50, "~", 1), (18, "1", 1), (19, "2", 1), (20, "3", 1), (21, "4", 1), (23, "5", 1), (22, "6", 1),
            (26, "7", 1), (28, "8", 1), (25, "9", 1), (29, "0", 1), (27, "-", 1), (24, "+", 1), (51, "⌫", 1.7),
        ],
        [
            (48, "⇥", 1.5), (12, "Q", 1), (13, "W", 1), (14, "E", 1), (15, "R", 1), (17, "T", 1), (16, "Y", 1),
            (32, "U", 1), (34, "I", 1), (31, "O", 1), (35, "P", 1), (33, "[", 1), (30, "]", 1), (42, "\\", 1.2),
        ],
        [
            (57, "⇪", 1.7), (0, "A", 1), (1, "S", 1), (2, "D", 1), (3, "F", 1), (5, "G", 1), (4, "H", 1), (38, "J", 1),
            (40, "K", 1), (37, "L", 1), (41, ";", 1), (39, "'", 1), (36, "↩", 2),
        ],
        [
            (56, "⇧", 2.1), (6, "Z", 1), (7, "X", 1), (8, "C", 1), (9, "V", 1), (11, "B", 1), (45, "N", 1),
            (46, "M", 1), (43, ",", 1), (47, ".", 1), (44, "/", 1), (60, "⇧", 2.6),
        ],
        [
            (63, "fn", 1), (59, "⌃", 1), (58, "⌥", 1), (55, "⌘", 1.3), (49, "空格", 4.8), (54, "⌘", 1.3), (61, "⌥", 1),
            (123, "←", 1), (126, "↑", 1), (125, "↓", 1), (124, "→", 1),
        ],
    ]
    init(_ counts: [String: Int]) {
        self.counts = counts
        super.init(frame: .zero)
        fixed(nil, 252)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        let peak = log1p(Double(max(1, counts.values.max() ?? 1)))
        for (i, row) in Self.rows.enumerated() {
            let unit = bounds.width / row.reduce(0) { $0 + $1.2 }
            var x = 0.0
            for (code, title, length) in row {
                let count = counts[String(code)] ?? 0
                let rect = NSRect(
                    x: x + 2, y: bounds.height - 42 * CGFloat(i + 1), width: unit * length - 4, height: 38)
                let amount = log1p(Double(count)) / peak
                (count == 0
                    ? NSColor.quaternaryLabelColor.withAlphaComponent(0.09)
                    : NSColor.systemBlue.withAlphaComponent(0.13 + amount * 0.87)).setFill()
                NSBezierPath(roundedRect: rect, xRadius: UI.Radius.key, yRadius: UI.Radius.key).fill()
                let color: NSColor = amount > 0.52 ? .white : .labelColor
                caption(
                    title, at: NSPoint(x: rect.midX, y: rect.midY - (count > 0 ? 0 : 7)), size: 12, color: color,
                    centered: true)
                if count > 0 {
                    let number = count < 10000 ? "\(count)" : "\(count/1000)k"
                    caption(number, at: .init(x: rect.midX, y: rect.minY + 3), size: 10, color: color, centered: true)
                }
                x += unit * length
            }
        }
    }
}

final class YearMap: NSView {
    private let dates: [(Date, Double?)]
    private let metric: Metric
    var selected: ((Date) -> Void)?
    private var hits: [(NSRect, Date)] = []
    var onHover: ((String?) -> Void)?
    private var tracking: NSTrackingArea?
    init(year: Date, days: [Date: Frame], metric: Metric) {
        self.metric = metric
        let cal = Calendar.current
        let interval = cal.dateInterval(of: .year, for: year)!
        var points = [(Date, Double?)]()
        var date = interval.start
        while date < interval.end {
            points.append((date, days[date]?.stats[metric]))
            date = cal.date(byAdding: .day, value: 1, to: date)!
        }
        self.dates = points
        super.init(frame: .zero)
        fixed(nil, 148)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseExited(with event: NSEvent) { onHover?(nil) }
    private func day(_ event: NSEvent) -> Date? {
        let point = convert(event.locationInWindow, from: nil)
        return hits.first { $0.0.contains(point) }?.1
    }
    override func mouseMoved(with event: NSEvent) {
        guard let d = day(event), let item = dates.first(where: { $0.0 == d }) else { onHover?(nil); return }
        onHover?(Fmt.date(d, "M 月 d 日 EEEE") + "    " + metric.format(item.1))
    }
    override func mouseDown(with event: NSEvent) { if let d = day(event) { selected?(d) } }
    override func resetCursorRects() {
        super.resetCursorRects()
        if selected != nil { addCursorRect(bounds.insetBy(dx: 12, dy: 12), cursor: .pointingHand) }
    }
    override func draw(_ dirtyRect: NSRect) {
        hits.removeAll()
        let cal = Calendar.current
        let offset = (cal.component(.weekday, from: dates[0].0) + 5) % 7
        let columnWidth = (bounds.width - 28) / CGFloat((dates.count + offset + 6) / 7)
        let rowHeight = (bounds.height - 28) / 7
        let high = max(1, dates.compactMap(\.1).max() ?? 1)
        for i in [0, 2, 4, 6] {
            caption(
                ["一", "", "三", "", "五", "", "日"][i], at: .init(x: 2, y: bounds.height - 33 - rowHeight * (CGFloat(i) + 0.5)))
        }
        for (i, point) in dates.enumerated() {
            let week = (i + offset) / 7
            let day = (i + offset) % 7
            let x = 25 + CGFloat(week) * columnWidth
            if cal.component(.day, from: point.0) == 1 {
                caption("\(cal.component(.month,from:point.0))月", at: .init(x: x, y: bounds.height - 18))
            }
            let rect = NSRect(x: x, y: bounds.height - 26 - CGFloat(day + 1) * rowHeight, width: columnWidth, height: rowHeight)
            let color =
                point.1.map { NSColor.systemBlue.withAlphaComponent(0.13 + sqrt(max(0, $0) / high) * 0.87) }
                ?? NSColor.labelColor.withAlphaComponent(0.06)
            color.setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 2.5, yRadius: 2.5).fill()
            hits.append((rect, point.0))
        }
    }
}
