import CoreGraphics
import Foundation

/// The Mac overlay, iPad vector layer and exported picture use top-left display coordinates.
enum LiveInkRenderer {
    static func laserBounds(at point: LiveInkPoint, size: CGSize) -> CGRect {
        CGRect(x: point.x * size.width - 6, y: point.y * size.height - 6, width: 12, height: 12)
    }

    static func drawLaser(_ dot: LiveLaserDot, in context: CGContext, size: CGSize) {
        let bounds = laserBounds(at: dot.point, size: size)
        let red = CGFloat((dot.rgb >> 16) & 255) / 255
        let green = CGFloat((dot.rgb >> 8) & 255) / 255
        let blue = CGFloat(dot.rgb & 255) / 255
        // Use a white rim when it has at least 3:1 contrast with the dot. Reverse both rings for light ink.
        func linear(_ value: CGFloat) -> CGFloat { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
        let luminance = 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        let rim: CGFloat = luminance <= 0.30 ? 1 : 0
        context.saveGState()
        defer { context.restoreGState() }
        context.setFillColor(gray: 1 - rim, alpha: 0.55)
        context.fillEllipse(in: bounds)
        context.setFillColor(gray: rim, alpha: 1)
        context.fillEllipse(in: bounds.insetBy(dx: 1, dy: 1))
        context.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
        context.fillEllipse(in: bounds.insetBy(dx: 2, dy: 2))
    }

    static func draw(_ strokes: [LiveInkStroke], in context: CGContext, size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: CGRect(origin: .zero, size: size))
        context.setLineJoin(.round)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        for stroke in strokes {
            guard let first = stroke.points.first, let last = stroke.points.last, stroke.color.count == 4,
                  let color = CGColor(colorSpace: space, components: stroke.color.map { CGFloat($0) }) else { continue }
            let width = max(0.5, size.width * stroke.width)
            let start = CGPoint(x: first.x * size.width, y: first.y * size.height)
            let end = CGPoint(x: last.x * size.width, y: last.y * size.height)
            let bounds = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                                width: abs(end.x - start.x), height: abs(end.y - start.y))
            context.setFillColor(color)
            context.setStrokeColor(color)
            context.setLineWidth(width)
            context.setLineCap(stroke.nib == .marker ? .square : .round)
            switch stroke.shape ?? .polyline {
            case .rectangle, .filledRectangle:
                let radius = min(bounds.width, bounds.height) * 0.2
                context.addPath(CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil))
                context.drawPath(using: stroke.shape == .filledRectangle ? .fill : .stroke)
            case .ellipse: context.strokeEllipse(in: bounds)
            case .filledEllipse: context.fillEllipse(in: bounds)
            case .polyline, .line, .arrow:
                if start == end && stroke.points.allSatisfy({ $0 == first }) {
                    let tip = CGRect(x: start.x - width / 2, y: start.y - width / 2, width: width, height: width)
                    if stroke.nib == .marker { context.fill(tip) }
                    else { context.fillEllipse(in: tip) }
                    continue
                }
                if stroke.shape == .arrow, stroke.arrowTip == .filled {
                    drawFilledArrow(from: start, to: end, width: width, displayWidth: size.width, in: context)
                    continue
                }
                context.beginPath()
                context.move(to: start)
                if stroke.shape == .line || stroke.shape == .arrow {
                    context.addLine(to: end)
                } else {
                    for p in stroke.points.dropFirst() { context.addLine(to: CGPoint(x: p.x * size.width, y: p.y * size.height)) }
                }
                if stroke.shape == .arrow {
                    let dx = end.x - start.x, dy = end.y - start.y
                    let length = hypot(dx, dy)
                    let head = headLength(length: length, width: width, displayWidth: size.width)
                    let angle = atan2(dy, dx)
                    addOpenHead(at: end, angle: angle, head: head, in: context)
                    if stroke.arrowTip == .double { addOpenHead(at: start, angle: angle + .pi, head: head, in: context) }
                }
                context.strokePath()
            }
        }
    }

    private static func headLength(length: CGFloat, width: CGFloat, displayWidth: CGFloat) -> CGFloat {
        min(length * 0.45, max(width * 3.5, displayWidth * 0.015))
    }

    private static func addOpenHead(at tip: CGPoint, angle: CGFloat, head: CGFloat, in context: CGContext) {
        for side in [-0.52, 0.52] {
            context.move(to: tip)
            context.addLine(to: CGPoint(x: tip.x - head * cos(angle + side), y: tip.y - head * sin(angle + side)))
        }
    }

    /// A single silhouette gives the junction the same opacity as the shaft and tip.
    private static func drawFilledArrow(from start: CGPoint, to end: CGPoint, width: CGFloat,
                                        displayWidth: CGFloat, in context: CGContext) {
        let dx = end.x - start.x, dy = end.y - start.y
        let length = hypot(dx, dy)
        let head = headLength(length: length, width: width, displayWidth: displayWidth)
        let neck = length - head * cos(0.52)
        let radius = width / 2
        let wing = max(radius, head * sin(0.52))
        context.saveGState()
        context.translateBy(x: start.x, y: start.y)
        context.rotate(by: atan2(dy, dx))
        context.beginPath()
        context.addLines(between: [
            CGPoint(x: 0, y: -radius), CGPoint(x: neck, y: -radius), CGPoint(x: neck, y: -wing),
            CGPoint(x: length, y: 0), CGPoint(x: neck, y: wing), CGPoint(x: neck, y: radius),
            CGPoint(x: 0, y: radius)
        ])
        context.addArc(center: .zero, radius: radius, startAngle: .pi / 2, endAngle: 3 * .pi / 2, clockwise: false)
        context.closePath()
        context.fillPath()
        context.restoreGState()
    }
}
