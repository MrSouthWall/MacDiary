import AppKit

extension StatusIcon {
    enum Part { case fixed, rotating }

    // The settings picker uses both parts together. Animated views keep the
    // circular reference features stationary so their edges never resample.
    func image(size: CGFloat, part: Part? = nil) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.scaleBy(x: rect.width / 20, y: rect.height / 20)
            context.setFillColor(NSColor.black.cgColor)
            context.setStrokeColor(NSColor.black.cgColor)
            context.setLineCap(.round)
            if part != .fixed { self.drawRotating(in: context) }
            if part != .rotating { self.drawFixed(in: context) }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = title
        return image
    }

    private func drawFixed(in c: CGContext) {
        func hub(_ radius: CGFloat) {
            c.fillEllipse(in: CGRect(x: 10 - radius, y: 10 - radius, width: 2 * radius, height: 2 * radius))
        }
        func ring(_ radius: CGFloat, _ width: CGFloat) {
            c.setLineWidth(width)
            c.strokeEllipse(in: CGRect(x: 10 - radius, y: 10 - radius, width: 2 * radius, height: 2 * radius))
        }
        switch self {
        case .gear: ring(4.6, 3.6)
        case .orbit: hub(3.65)
        case .vinyl: hub(1.45)
        case .radar:
            ring(8, 1.5)
            ring(4.5, 1.25)
            hub(1.65)
        case .yinYang: ring(8, 1.45)
        }
    }

    private func drawRotating(in c: CGContext) {
        c.saveGState()
        defer { c.restoreGState() }
        func disk(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) {
            c.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
        }
        func arc(_ radius: CGFloat, _ start: CGFloat, _ end: CGFloat, _ width: CGFloat) {
            c.setLineWidth(width)
            c.addArc(center: CGPoint(x: 10, y: 10), radius: radius, startAngle: start * .pi / 180,
                     endAngle: end * .pi / 180, clockwise: false)
            c.strokePath()
        }
        switch self {
        case .orbit:
            arc(7.6, -14, 284, 1.7)
            disk(15.37, 4.63, 2.45)
        case .vinyl:
            disk(10, 10, 8.6)
            c.setBlendMode(.clear)
            disk(10, 10, 3.4)
            arc(6.5, 190, 260, 1.3)
            arc(5, 15, 45, 1.25)
        case .radar:
            c.move(to: CGPoint(x: 10, y: 10))
            c.addArc(center: CGPoint(x: 10, y: 10), radius: 8, startAngle: -.pi / 2,
                     endAngle: -.pi / 6, clockwise: false)
            c.fillPath()
        case .yinYang:
            c.addArc(center: CGPoint(x: 10, y: 10), radius: 8, startAngle: .pi / 2,
                     endAngle: 3 * .pi / 2, clockwise: false)
            c.addArc(center: CGPoint(x: 10, y: 6), radius: 4, startAngle: -.pi / 2,
                     endAngle: .pi / 2, clockwise: false)
            c.addArc(center: CGPoint(x: 10, y: 14), radius: 4, startAngle: -.pi / 2,
                     endAngle: .pi / 2, clockwise: true)
            c.fillPath()
            disk(10, 14, 1.55)
            c.setBlendMode(.clear)
            disk(10, 6, 1.55)
        case .gear:
            // Repeat one rounded tooth about the exact centre. Its root overlaps
            // the fixed ring but stays well clear of the hole.
            c.translateBy(x: 10, y: 10)
            for _ in 0..<8 {
                c.move(to: CGPoint(x: -2.1, y: -5))
                c.addLine(to: CGPoint(x: -1.55, y: -8))
                c.addQuadCurve(to: CGPoint(x: -0.85, y: -8.6), control: CGPoint(x: -1.45, y: -8.6))
                c.addLine(to: CGPoint(x: 0.85, y: -8.6))
                c.addQuadCurve(to: CGPoint(x: 1.55, y: -8), control: CGPoint(x: 1.45, y: -8.6))
                c.addLine(to: CGPoint(x: 2.1, y: -5))
                c.closePath()
                c.rotate(by: .pi / 4)
            }
            c.fillPath()
        }
    }
}
