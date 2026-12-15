import PencilKit
import UIKit

/// Keep native PencilKit detail when the Mac confirms the same document on a return visit.
@MainActor
struct LivePadDrawings {
    private struct Entry {
        let drawing: PKDrawing
        let strokes: [LiveInkStroke]
        let size: CGSize
    }

    private var entries: [UUID: Entry] = [:]

    mutating func keep(_ documents: Set<UUID>) {
        entries = entries.filter { documents.contains($0.key) }
    }

    mutating func remember(_ document: UUID, input: LiveCanvasInput, size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        entries[document] = Entry(drawing: input.committedDrawing, strokes: input.committed, size: size)
    }

    func drawing(for document: UUID, strokes: [LiveInkStroke], size: CGSize) -> PKDrawing {
        if let saved = entries[document], saved.strokes == strokes, saved.size == size { return saved.drawing }
        let restored = strokes.compactMap { stroke -> PKStroke? in
            guard stroke.shape == nil, stroke.color.count == 4, !stroke.points.isEmpty else { return nil }
            let rgba = stroke.color
            let color = UIColor(red: rgba[0], green: rgba[1], blue: rgba[2], alpha: rgba[3])
            let diameter = stroke.width * size.width
            let points = stroke.points.enumerated().map { index, point in
                PKStrokePoint(location: CGPoint(x: point.x * size.width, y: point.y * size.height),
                              timeOffset: Double(index) / 120, size: CGSize(width: diameter, height: diameter),
                              opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
            }
            return PKStroke(ink: PKInk(stroke.nib == .marker ? .marker : .pen, color: color),
                            path: PKStrokePath(controlPoints: points, creationDate: .now))
        }
        return PKDrawing(strokes: restored)
    }
}
