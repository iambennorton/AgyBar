import AppKit

/// Visual state rendered into the monochrome menu bar template icon.
enum StatusIconState: Equatable {
    case loading
    case quota(remainingFraction: Double, isStale: Bool, hasError: Bool)
    case error
}

/// Renders crisp 18x18pt monochrome template ring icons for `NSStatusItem`.
enum StatusIconRenderer {
    private static let iconSize = NSSize(width: 18, height: 18)
    private static let center = NSPoint(x: 9, y: 9)
    private static let radius: CGFloat = 6.5

    static func render(state: StatusIconState) -> NSImage {
        let image = NSImage(size: iconSize, flipped: false) { _ in
            switch state {
            case .loading:
                drawArc(
                    startAngle: 90,
                    endAngle: -180,
                    lineWidth: 2.0,
                    color: NSColor.black.withAlphaComponent(0.45)
                )
                drawCenterDot(diameter: 2.5, color: NSColor.black)

            case .quota(let remainingFraction, let isStale, let hasError):
                let clamped = min(max(remainingFraction, 0.0), 1.0)
                drawTrackRing(color: NSColor.black.withAlphaComponent(0.25), lineWidth: 2.0)

                if clamped >= 0.999 {
                    drawTrackRing(
                        color: NSColor.black.withAlphaComponent(isStale ? 0.55 : 1.0),
                        lineWidth: 2.2
                    )
                } else if clamped > 0.001 {
                    let endAngle = 90.0 - CGFloat(clamped * 360.0)
                    drawArc(
                        startAngle: 90,
                        endAngle: endAngle,
                        lineWidth: 2.2,
                        color: NSColor.black.withAlphaComponent(isStale ? 0.55 : 1.0)
                    )
                }

                if hasError {
                    drawExclamation(color: NSColor.black)
                }

            case .error:
                drawTrackRing(color: NSColor.black.withAlphaComponent(0.35), lineWidth: 2.0)
                drawExclamation(color: NSColor.black)
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func drawTrackRing(color: NSColor, lineWidth: CGFloat) {
        let rect = NSRect(
            x: center.x - radius,
            y: center.y - radius,
            width: radius * 2,
            height: radius * 2
        )
        let path = NSBezierPath(ovalIn: rect)
        path.lineWidth = lineWidth
        color.setStroke()
        path.stroke()
    }

    private static func drawArc(
        startAngle: CGFloat,
        endAngle: CGFloat,
        lineWidth: CGFloat,
        color: NSColor
    ) {
        let path = NSBezierPath()
        path.appendArc(
            withCenter: center,
            radius: radius,
            startAngle: startAngle,
            endAngle: endAngle,
            clockwise: true
        )
        path.lineWidth = lineWidth
        path.lineCapStyle = .round
        color.setStroke()
        path.stroke()
    }

    private static func drawCenterDot(diameter: CGFloat, color: NSColor) {
        let rect = NSRect(
            x: center.x - diameter / 2,
            y: center.y - diameter / 2,
            width: diameter,
            height: diameter
        )
        let dot = NSBezierPath(ovalIn: rect)
        color.setFill()
        dot.fill()
    }

    private static func drawExclamation(color: NSColor) {
        let bar = NSBezierPath()
        bar.move(to: NSPoint(x: center.x, y: center.y + 3.0))
        bar.line(to: NSPoint(x: center.x, y: center.y - 0.5))
        bar.lineWidth = 1.6
        bar.lineCapStyle = .round
        color.setStroke()
        bar.stroke()

        let dotRect = NSRect(
            x: center.x - 0.9,
            y: center.y - 3.6,
            width: 1.8,
            height: 1.8
        )
        let dot = NSBezierPath(ovalIn: dotRect)
        color.setFill()
        dot.fill()
    }
}
