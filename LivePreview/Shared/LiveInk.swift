import Foundation

struct LiveInkPoint: Codable, Equatable, Sendable {
    let x: Double
    let y: Double
}

/// A held contact on the display. The 24-bit sRGB color travels with its position.
struct LiveLaserDot: Equatable, Sendable {
    let point: LiveInkPoint
    let rgb: UInt32
}

enum LiveHistoryAction: String, Codable {
    case undo, redo, clear, clearAll
}

struct LiveHistoryStatus: Codable, Equatable {
    let undoCount: Int
    let redoCount: Int

    func allows(_ action: LiveHistoryAction) -> Bool {
        switch action {
        case .undo: undoCount > 0
        case .redo: redoCount > 0
        case .clear, .clearAll: true
        }
    }
}

enum LiveInkShape: String, Codable, Sendable, CaseIterable {
    case polyline, rectangle, filledRectangle, ellipse, filledEllipse, line, arrow

    var isRectangle: Bool { self == .rectangle || self == .filledRectangle }
}

enum LiveInkNib: String, Codable, Sendable { case marker }
/// Archived and older peer strokes can carry this field. Both values render with rounded corners.
enum LiveRectangleCorners: String, Codable, Sendable, CaseIterable { case square, beveled }
enum LiveArrowTip: String, Codable, Sendable, CaseIterable { case open, filled, double }

struct LiveInkStroke: Codable, Equatable, Sendable {
    let points: [LiveInkPoint]
    /// Diameter relative to the width of the selected display.
    let width: Double
    let color: [Double]
    /// Absent for sampled PencilKit strokes, including documents from the first preview.
    var shape: LiveInkShape? = nil
    /// Preserved by the iPad when its next full drawing acknowledges a Mac addition.
    var macID: UUID? = nil
    /// Older documents omit the nib and retain their original round strokes.
    var nib: LiveInkNib? = nil
    /// Missing styles preserve the original rectangle and open arrowhead.
    var corners: LiveRectangleCorners? = nil
    var arrowTip: LiveArrowTip? = nil
}

struct LiveInk: Codable, Equatable, Sendable {
    let strokes: [LiveInkStroke]
    /// Names the exact editable PencilKit layer on its originating iPad. Vectors keep this identity.
    var nativeRevision: UUID? = nil

    static let maximumStrokes = 256
    static let maximumPoints = 24_000
    static let maximumBytes = 512 * 1024

    static func read(_ bytes: Data) -> Self? {
        guard bytes.count <= maximumBytes, let ink = try? JSONDecoder().decode(Self.self, from: bytes), ink.isValid else { return nil }
        return ink
    }

    var isValid: Bool {
        guard strokes.count <= Self.maximumStrokes else { return false }
        var count = 0
        for stroke in strokes {
            count += stroke.points.count
            guard count <= Self.maximumPoints, !stroke.points.isEmpty, (0...1).contains(stroke.width), stroke.width > 0,
                  stroke.color.count == 4, stroke.color.allSatisfy({ (0...1).contains($0) }),
                  stroke.points.allSatisfy({ (0...1).contains($0.x) && (0...1).contains($0.y) }) else { return false }
            if let shape = stroke.shape, shape != .polyline && stroke.points.count != 2 { return false }
            if stroke.nib != nil, let shape = stroke.shape, shape != .polyline { return false }
            if stroke.corners != nil, stroke.shape?.isRectangle != true { return false }
            if stroke.arrowTip != nil, stroke.shape != .arrow { return false }
        }
        return true
    }
}
