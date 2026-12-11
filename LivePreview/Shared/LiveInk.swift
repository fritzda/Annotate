import Foundation

struct LiveInkPoint: Codable {
    let x: Double
    let y: Double
}

struct LiveInkStroke: Codable {
    let points: [LiveInkPoint]
    /// Diameter relative to the width of the selected display.
    let width: Double
    let color: [Double]
}

struct LiveInk: Codable {
    let strokes: [LiveInkStroke]

    static let maximumStrokes = 256
    static let maximumPoints = 24_000
    static let maximumBytes = 512 * 1024

    static func read(_ bytes: Data) -> Self? {
        guard bytes.count <= maximumBytes, let ink = try? JSONDecoder().decode(Self.self, from: bytes),
              ink.strokes.count <= maximumStrokes else { return nil }
        var count = 0
        for stroke in ink.strokes {
            count += stroke.points.count
            guard count <= maximumPoints, !stroke.points.isEmpty, (0...1).contains(stroke.width), stroke.width > 0,
                  stroke.color.count == 4, stroke.color.allSatisfy({ (0...1).contains($0) }),
                  stroke.points.allSatisfy({ (0...1).contains($0.x) && (0...1).contains($0.y) }) else { return nil }
        }
        return ink
    }
}
