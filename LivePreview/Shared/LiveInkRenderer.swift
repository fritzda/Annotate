import CoreGraphics
import Foundation

/// The Mac overlay, iPad vector layer and exported picture use top-left display coordinates.
enum LiveInkRenderer {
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
            case .rectangle: context.stroke(bounds)
            case .filledRectangle: context.fill(bounds)
            case .ellipse: context.strokeEllipse(in: bounds)
            case .filledEllipse: context.fillEllipse(in: bounds)
            case .polyline, .line, .arrow:
                if start == end && stroke.points.allSatisfy({ $0 == first }) {
                    let tip = CGRect(x: start.x - width / 2, y: start.y - width / 2, width: width, height: width)
                    if stroke.nib == .marker { context.fill(tip) }
                    else { context.fillEllipse(in: tip) }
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
                    let head = min(length * 0.45, max(width * 3.5, size.width * 0.015))
                    let angle = atan2(dy, dx)
                    for side in [-0.52, 0.52] {
                        context.move(to: end)
                        context.addLine(to: CGPoint(x: end.x - head * cos(angle + side), y: end.y - head * sin(angle + side)))
                    }
                }
                context.strokePath()
            }
        }
    }
}
