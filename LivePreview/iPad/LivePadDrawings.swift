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
    let native = NativeInkArchive()

    mutating func keep(_ documents: Set<UUID>) {
        entries = entries.filter { documents.contains($0.key) }
        native.keep(documents)
    }

    mutating func remember(_ document: UUID, input: LiveCanvasInput, size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        entries[document] = Entry(drawing: input.committedDrawing, strokes: input.committed, size: size)
    }

    func drawing(for document: UUID, strokes: [LiveInkStroke], size: CGSize, revision: UUID? = nil) -> PKDrawing {
        if let revision, let drawing = native.drawing(document: document, revision: revision, size: size) { return drawing }
        if strokes.isEmpty { return PKDrawing() }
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

/// Store each unchanged PencilKit stroke once, even when hundreds of revisions reference it.
/// The byte limit covers each unique stroke's native archive plus each revision's index.
@MainActor
final class NativeInkArchive {
    private struct Stroke {
        let bytes: Int
        var uses: Int
    }
    private struct Version {
        let document: UUID
        let revision: UUID
        let size: CGSize
        let drawing: PKDrawing
        let strokes: [PKStrokeReference]
        var bytes: Int { 256 + strokes.count * 2 * MemoryLayout<ObjectIdentifier>.stride }
    }

    private var pool = [ObjectIdentifier: Stroke]()
    private var versions = [Version]()
    private let maxVersions: Int
    private let maxBytes: Int
    private(set) var bytes = 0

    init(maxVersions: Int = 2048, maxBytes: Int = 64 * 1024 * 1024) {
        self.maxVersions = maxVersions
        self.maxBytes = maxBytes
    }

    func revisions(for document: UUID) -> [UUID] {
        versions.filter { $0.document == document }.map(\.revision)
    }

    func keep(_ documents: Set<UUID>) {
        for i in versions.indices.reversed() where !documents.contains(versions[i].document) { remove(at: i) }
    }

    /// Returns true when eviction may have shortened an available history.
    func remember(_ drawing: PKDrawing, document: UUID, revision: UUID, size: CGSize) -> Bool {
        guard !versions.contains(where: { $0.document == document && $0.revision == revision }) else { return false }
        let references = drawing.strokes.map { stroke in
            let reference = stroke as PKStrokeReference
            let id = ObjectIdentifier(reference)
            if pool[id] == nil {
                let cost = 256 + PKDrawing(strokes: [stroke]).dataRepresentation().count
                pool[id] = Stroke(bytes: cost, uses: 0)
                bytes += cost
            }
            pool[id]!.uses += 1
            return reference
        }
        let version = Version(document: document, revision: revision, size: size, drawing: drawing, strokes: references)
        bytes += version.bytes
        versions.append(version)
        var evicted = false
        while versions.count > maxVersions || bytes > maxBytes {
            remove(at: 0)
            evicted = true
        }
        return evicted
    }

    func drawing(document: UUID, revision: UUID, size: CGSize) -> PKDrawing? {
        guard let version = versions.last(where: { $0.document == document && $0.revision == revision }) else { return nil }
        let drawing = version.drawing
        guard size != version.size, version.size.width > 0, version.size.height > 0 else { return drawing }
        return drawing.transformed(using: CGAffineTransform(scaleX: size.width / version.size.width,
                                                             y: size.height / version.size.height))
    }

    private func remove(at index: Int) {
        let version = versions.remove(at: index)
        bytes -= version.bytes
        for reference in version.strokes {
            let id = ObjectIdentifier(reference)
            pool[id]!.uses -= 1
            if pool[id]!.uses == 0 { bytes -= pool.removeValue(forKey: id)!.bytes }
        }
    }
}
