import AppKit

/// A bounded ratio. Missing readings and zero denominators have no arc.
final class RatioRing: NSView {
    let fraction: Double
    let color: NSColor

    static func share(_ value: Double?, of total: Double?) -> Double? {
        guard let value, let total, value.isFinite, total.isFinite, total > 0, value >= 0, value <= total else { return nil }
        return value / total
    }

    init(_ title: String, fraction: Double, color: NSColor, size: CGFloat = 100) {
        self.fraction = fraction
        self.color = color
        super.init(frame: .zero)
        fixed(size, size)
        let text = Metric.cpu.format(fraction * 100)
        let value = UI.label(text, size >= 96 && text.count < 5 ? .number : .smallNumber)
        let name = UI.label(title, .caption)
        value.alignment = .center
        name.alignment = .center
        let center = UI.column([value, name], gap: 0)
        center.translatesAutoresizingMaskIntoConstraints = false
        addSubview(center)
        NSLayoutConstraint.activate([
            center.centerXAnchor.constraint(equalTo: centerXAnchor),
            center.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        let reading = title + " " + text
        toolTip = reading
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(reading)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        Self.drawRing(in: bounds, fraction: fraction, color: color)
    }
    static func drawRing(in bounds: NSRect, fraction: Double, color: NSColor) {
        let width = bounds.width * 0.096
        let circle = bounds.insetBy(dx: width / 2, dy: width / 2)
        let track = NSBezierPath(ovalIn: circle)
        track.lineWidth = width
        color.withAlphaComponent(0.13).setStroke()
        track.stroke()
        guard fraction > 0 else { return }
        color.setStroke()
        if fraction == 1 {
            track.stroke()
            return
        }
        let arc = NSBezierPath()
        arc.appendArc(withCenter: NSPoint(x: circle.midX, y: circle.midY), radius: circle.width / 2,
                      startAngle: 90, endAngle: 90 - 360 * fraction, clockwise: true)
        arc.lineCapStyle = .round
        arc.lineWidth = width
        arc.stroke()
    }
}

/// Use the same scale within a comparison. A distribution instead fills the track with its parts.
final class ValueBar: NSView {
    private let parts: [(Double, NSColor)]
    private let maximum: Double
    init(_ parts: [(Double, NSColor)], maximum: Double? = nil, height: CGFloat = 8) {
        self.parts = parts.filter { $0.0.isFinite && $0.0 > 0 }
        self.maximum = maximum ?? self.parts.reduce(0) { $0 + $1.0 }
        super.init(frame: .zero)
        fixed(nil, height)
        setAccessibilityElement(false) // Each part is also printed alongside the bar.
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.height / 2
        let track = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        NSColor.labelColor.withAlphaComponent(0.065).setFill()
        track.fill()
        guard maximum.isFinite, maximum > 0 else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        track.addClip()
        var x: CGFloat = 0
        for (value, color) in parts {
            let width = bounds.width * min(1, value / maximum)
            let rect = NSRect(x: x, y: 0, width: width, height: bounds.height)
            color.setFill()
            if parts.count == 1 {
                NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            } else {
                rect.fill()
            }
            x += width
        }
    }
}

/// Tiny time series for the overview. Keep timestamp spacing and bound the amount of work per redraw.
final class Sparkline: NSView {
    private let points: [NSPoint]
    private let color: NSColor
    init?(_ values: [(Date, Double)], color: NSColor, title: String, metric: Metric) {
        guard let first = values.first, let last = values.last, first.0 < last.0,
            let peak = values.map(\.1).max(), peak.isFinite else { return nil }
        let span = last.0.timeIntervalSince(first.0)
        let scale = peak > 0 ? peak : 1
        // Preserve local peaks when years of samples share a small plot.
        let bucketSize = max(1, (values.count + 119) / 120)
        var normalized = [NSPoint]()
        for start in stride(from: 0, to: values.count, by: bucketSize) {
            let bucket = values[start..<min(start + bucketSize, values.count)]
            guard let point = bucket.max(by: { $0.1 < $1.1 }) else { continue }
            normalized.append(NSPoint(x: point.0.timeIntervalSince(first.0) / span, y: point.1 / scale))
        }
        points = normalized
        self.color = color
        super.init(frame: .zero)
        fixed(nil, 36)
        let text = title + " · 峰值 " + metric.format(peak)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(text)
        toolTip = text
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        let plot = bounds.insetBy(dx: 2, dy: 3)
        let path = NSBezierPath()
        for (i, point) in points.enumerated() {
            let p = NSPoint(x: plot.minX + point.x * plot.width, y: plot.minY + point.y * plot.height)
            if i == 0 { path.move(to: p) } else { path.line(to: p) }
        }
        let under = path.copy() as! NSBezierPath
        under.line(to: NSPoint(x: path.currentPoint.x, y: 0))
        under.line(to: NSPoint(x: path.bounds.minX, y: 0))
        under.close()
        NSGradient(starting: color.withAlphaComponent(0.015), ending: color.withAlphaComponent(0.21))?
            .draw(in: under, angle: 90)
        color.setStroke()
        path.lineJoinStyle = .round
        path.lineCapStyle = .round
        path.lineWidth = 1.8
        path.stroke()
    }
}

private final class DayBar: NSView {
    let fraction: CGFloat
    init(_ fraction: CGFloat) {
        self.fraction = fraction
        super.init(frame: .zero)
        fixed(nil, 72)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        let width = min(44, bounds.width * 0.54)
        let rect = NSRect(x: bounds.midX - width / 2, y: 0, width: width, height: bounds.height * fraction)
        NSColor.systemBlue.withAlphaComponent(fraction == 1 ? 1 : 0.58).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
    }
}

extension UI {
    static func weekdays(_ averages: [Int: Double], metric: Metric) -> NSView {
        let peak = averages.values.max() ?? 0
        let cells = [2, 3, 4, 5, 6, 7, 1].map { day -> NSView in
            let value = averages[day]
            let title = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"][day - 1]
            let amount = label(metric.format(value), .axis)
            let name = label(title, .emphasis)
            amount.alignment = .center
            name.alignment = .center
            let bar = DayBar(peak > 0 ? (value ?? 0) / peak : 0)
            let entry = column([amount, bar, name], gap: Space.small)
            entry.toolTip = title + "  " + metric.format(value)
            return entry
        }
        return row(cells, gap: Space.tight, equal: true)
    }

    static func comparisonRow(_ title: String, metric: Metric, before: Double?, after: Double?) -> NSView {
        let maximum = max(before ?? 0, after ?? 0)
        func entry(_ value: Double?, color: NSColor) -> NSView {
            let amount = label(metric.format(value), .amount).fixed(106)
            amount.alignment = .right
            amount.toolTip = metric.format(value)
            let bar = ValueBar([(value ?? 0, color)], maximum: maximum)
            if value == nil { bar.alphaValue = 0 }
            return row([bar, amount])
        }
        let change: String
        if let before, let after, before > 0 {
            change = String(format: "%+.1f%%", (after / before - 1) * 100)
        } else {
            change = "—"
        }
        let delta = label(change, .amount).fixed(88)
        delta.alignment = .right
        delta.toolTip = change == "—" ? "缺少可比较的数值或前段日均为零" : change
        let pair = column([entry(before, color: .systemBlue), entry(after, color: .systemTeal)], gap: Space.tight)
        return row([label(title, .emphasis).fixed(106), pair, delta], gap: Space.section)
    }

    static let seriesColors: [NSColor] = [.systemBlue, .systemTeal, .systemOrange, .systemIndigo]

    static func distribution(_ items: [(String, Double, String)], height: CGFloat = 12, stacked: Bool = false) -> NSView {
        let parts = items.enumerated().map { ($0.element.1, seriesColors[$0.offset % seriesColors.count]) }
        let legend = items.enumerated().map { i, item -> NSView in
            let title = label(item.0, .emphasis, color: .secondaryLabelColor)
            title.toolTip = item.0
            let value = label(item.2, .amount)
            let swatch = icon("circle.fill", 8, color: parts[i].1)
            value.toolTip = item.2
            if stacked {
                return column([row([swatch, title], gap: Space.tight), value], gap: Space.tight)
            }
            value.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            return row([swatch, title, space(), value], gap: Space.tight)
        }
        return column([ValueBar(parts, height: height), row(legend, gap: Space.page, equal: true)], gap: Space.small)
    }
}
