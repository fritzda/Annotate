import PencilKit
import UIKit

/// Sample PencilKit's visible splines in display-local, top-left coordinates.
@MainActor
enum CanvasInk {
    private struct Segment {
        let stroke: PKStroke
        let range: ClosedRange<CGFloat>
        let desiredPoints: Int
    }

    static func point(_ location: CGPoint, in size: CGSize) -> LiveInkPoint {
        LiveInkPoint(x: unit(location.x / size.width), y: unit(location.y / size.height))
    }

    static func width(_ points: CGFloat, in size: CGSize) -> Double {
        max(0.00001, unit(points / size.width))
    }

    static func color(_ color: UIColor, opacity: CGFloat = 1) -> [Double] {
        let light = color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        if let values = light.cgColor.converted(to: space, intent: .defaultIntent, options: nil)?.components,
           values.count == 4 { return [unit(values[0]), unit(values[1]), unit(values[2]), unit(values[3] * opacity)] }
        return [0, 0, 0, unit(opacity)]
    }

    static func rgb(_ value: UIColor) -> UInt32 {
        color(value).prefix(3).reduce(UInt32(0)) { ($0 << 8) | UInt32(($1 * 255).rounded()) }
    }

    private static func unit(_ value: CGFloat) -> Double {
        Double((max(0, min(1, value)) * 100_000).rounded()) / 100_000
    }

    static func committed(_ drawing: PKDrawing, in size: CGSize) -> [LiveInkStroke] {
        guard size.width > 0, size.height > 0 else { return [] }
        var segments: [Segment] = []
        for stroke in drawing.strokes {
            let path = stroke.path
            guard !path.isEmpty else { continue }
            let ranges = stroke.mask == nil ? [0...CGFloat(path.count - 1)] : stroke.maskedPathRanges
            for range in ranges {
                let desired = min(4096, 1 + 2 * Int(ceil(range.upperBound - range.lowerBound)))
                segments.append(Segment(stroke: stroke, range: range, desiredPoints: desired))
                if segments.count == LiveInk.maximumStrokes { break }
            }
            if segments.count == LiveInk.maximumStrokes { break }
        }
        // Budget wire bytes as well as points. Leave room for the uncommitted stroke.
        let budget = min(12_000, LiveInk.maximumPoints - 2048)
        let extra = segments.reduce(0) { $0 + max(0, $1.desiredPoints - 2) }
        let fraction = min(1, Double(budget - 2 * segments.count) / Double(max(1, extra)))
        return segments.map { segment in
            let stroke = segment.stroke
            let range = segment.range
            let count = min(segment.desiredPoints, 2 + Int(Double(max(0, segment.desiredPoints - 2)) * fraction))
            let middle = stroke.path.interpolatedPoint(at: (range.lowerBound + range.upperBound) / 2)
            let affine = stroke.transform
            let scale = sqrt(abs(affine.a * affine.d - affine.b * affine.c))
            let points = (0..<count).map { index in
                let t = CGFloat(index) / CGFloat(max(1, count - 1))
                let param = range.lowerBound + (range.upperBound - range.lowerBound) * t
                return point(stroke.path.interpolatedLocation(at: param).applying(affine), in: size)
            }
            return LiveInkStroke(points: points, width: width(middle.size.width * scale, in: size),
                                 color: color(stroke.ink.color, opacity: middle.opacity),
                                 nib: stroke.ink.inkType == .marker ? .marker : nil)
        }
    }
}
