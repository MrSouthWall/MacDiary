import AppKit

extension StatusIcon {
    // Scale the same 20-point artwork for the menu bar and both pickers.
    func image(size: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.scaleBy(x: rect.width / 20, y: rect.height / 20)
            context.setFillColor(NSColor.black.cgColor)
            context.setStrokeColor(NSColor.black.cgColor)
            context.setLineCap(.round)
            self.draw(in: context)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = title
        return image
    }

    private func draw(in c: CGContext) {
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
            disk(10, 10, 3.65)
            disk(15.37, 4.63, 2.45)
        case .vinyl:
            disk(10, 10, 8.6)
            c.setBlendMode(.clear)
            disk(10, 10, 3.4)
            arc(6.5, 190, 260, 1.3)
            arc(5, 15, 45, 1.25)
            c.setBlendMode(.normal)
            disk(10, 10, 1.45)
        case .radar:
            arc(8, 0, 360, 1.5)
            arc(4.5, 0, 360, 1.25)
            disk(10, 10, 1.65)
            c.move(to: CGPoint(x: 10, y: 10))
            c.addArc(center: CGPoint(x: 10, y: 10), radius: 8, startAngle: -.pi / 2,
                     endAngle: -.pi / 4, clockwise: false)
            c.fillPath()
        case .yinYang:
            arc(8, 0, 360, 1.45)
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
            let gear = NSImage(systemSymbolName: rawValue, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 32, weight: .regular))
            gear?.draw(in: CGRect(x: 0, y: 0, width: 20, height: 20))
        }
    }
}
