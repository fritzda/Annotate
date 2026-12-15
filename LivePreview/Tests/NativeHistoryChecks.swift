import PencilKit
import UIKit

/// Runs with the iPad sources on Mac Catalyst, without a device or a sharing session.
@main @MainActor
private enum NativeHistoryChecks {
    static func main() {
        let archive = NativeInkArchive()
        let document = UUID(), other = UUID()
        let size = CGSize(width: 1024, height: 768)
        let transform = CGAffineTransform(translationX: 5, y: 9)
        var marks = [PKStroke](), revisions = [UUID](), originals = [PKDrawing]()
        var board = PKDrawing()
        for index in 0..<240 {
            var points = [PKStrokePoint]()
            for part in 0..<5 {
                let location = CGPoint(x: CGFloat(index + part), y: CGFloat(40 + part))
                let diameter = CGSize(width: CGFloat(2 + part), height: CGFloat(8 - part))
                points.append(PKStrokePoint(location: location, timeOffset: Double(part) / 120, size: diameter,
                                            opacity: 0.41, force: 0.82, azimuth: 0.4, altitude: 0.7))
            }
            let path = PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: Double(index)))
            marks.append(PKStroke(ink: PKInk(.marker, color: .magenta), path: path, transform: transform, randomSeed: UInt32(index)))
            revisions.append(UUID())
            board.append(PKDrawing(strokes: [marks[index]]))
            originals.append(board)
            precondition(!archive.remember(board, document: document, revision: revisions[index], size: size))
        }
        for (i, revision) in revisions.enumerated() {
            let restored = archive.drawing(document: document, revision: revision, size: size)!
            precondition(restored == originals[i])
            precondition(restored.strokes.last!.transform == transform && restored.strokes.last!.ink.inkType == .marker)
            precondition(archive.drawing(document: other, revision: revision, size: size) == nil)
        }
        precondition(archive.bytes < 3 * 1024 * 1024)
        let cropped = PKDrawing(strokes: [marks[4], marks[105]])
        let surface = LiveCanvasSurface()
        let row = LiveDisplayDescriptor(id: UUID(), documentID: document, name: "Authorized fixture", width: 1024, height: 768, rotation: 0)
        surface.reset()
        _ = surface.configure(for: row)
        surface.showFrozenDrawing()
        surface.canvas.drawing = cropped
        precondition(surface.video == nil && surface.canvas.superview?.isHidden == false && surface.canvas.drawing == cropped)
        surface.reset()
        precondition(surface.video == nil && surface.canvas.superview?.isHidden == true && surface.canvas.drawing.strokes.isEmpty)
        let erased = UUID()
        precondition(!archive.remember(cropped, document: document, revision: erased, size: size))
        precondition(archive.drawing(document: document, revision: erased, size: size) == cropped)
        let full = archive.drawing(document: document, revision: revisions.last!, size: size)!
        precondition(full.strokes.count == 240 && full.strokes[105].randomSeed == 105)
        let doubled = CGSize(width: size.width * 2, height: size.height * 2)
        let scaled = archive.drawing(document: document, revision: erased, size: doubled)!
        precondition(scaled.bounds == cropped.transformed(using: CGAffineTransform(scaleX: 2, y: 2)).bounds)
        let limited = NativeInkArchive(maxVersions: 2, maxBytes: 4 * 1024 * 1024)
        for i in 0..<3 {
            let didEvict = limited.remember(cropped, document: document, revision: revisions[i], size: size)
            precondition(didEvict == (i == 2))
        }
        precondition(limited.revisions(for: document) == Array(revisions[1...2]))
        limited.keep([])
        precondition(limited.bytes == 0)
        print("PASS 240 exact PencilKit revisions, marker shape, pressure, erasure, document scoping, resize and bounded shared storage (\(archive.bytes) bytes)")
    }
}
