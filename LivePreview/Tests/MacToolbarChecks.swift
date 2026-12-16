import AppKit

@main
enum MacToolbarChecks {
    @MainActor
    static func main() throws {
        let frame = CGRect(x: -1280, y: 40, width: 1280, height: 800)
        let panel = CGSize(width: 100, height: 200)
        for edge in LiveToolbarEdge.allCases {
            let origin = edge.panelOrigin(size: panel, in: frame)
            let area = CGRect(origin: origin, size: panel)
            precondition(frame.contains(area))
            let point = CGPoint(x: area.midX - frame.minX, y: frame.maxY - area.midY)
            precondition(LiveToolbarEdge.nearest(to: point, in: CGRect(origin: .zero, size: frame.size)) == edge)
            let remaining = edge.canvas(in: frame, reserving: 54)
            precondition(remaining.width == frame.width - (edge.horizontal ? 0 : 54))
            precondition(remaining.height == frame.height - (edge.horizontal ? 54 : 0))
            precondition(remaining.minX == frame.minX + (edge == .left ? 54 : 0))
            precondition(remaining.minY == frame.minY + (edge == .top ? 54 : 0))
        }
        let points = [LiveInkPoint(x: 0.15, y: 0.25), LiveInkPoint(x: 0.75, y: 0.8)]
        let red = LiveInkStroke(points: points, width: 0.02, color: [1, 0, 0, 1], shape: .line)
        var first = red
        first.macID = UUID()
        var second = red
        second.macID = UUID()
        let empty = LiveInk(strokes: [])
        let tablet = LiveInk(strokes: [red])
        let epoch = UUID()
        var additions = MacInkAdditions()
        let local = additions.add(first, to: empty, epoch: epoch)!
        let both = additions.add(second, to: local, epoch: epoch)!
        precondition(both.strokes == [first, second])
        precondition(additions.merge(tablet, epoch: epoch, preview: false).strokes == [red, first, second])
        precondition(additions.merge(LiveInk(strokes: [first]), epoch: epoch, preview: true).strokes == [first, second])
        precondition(additions.merge(tablet, epoch: epoch, preview: true).strokes == [red, first, second])
        let partial = LiveInk(strokes: [red, first])
        precondition(additions.merge(partial, epoch: epoch, preview: false).strokes == [red, first, second])
        precondition(additions.merge(tablet, epoch: epoch, preview: false).strokes == [red, second])
        precondition(additions.merge(empty, epoch: UUID(), preview: false) == empty)
        precondition(!additions.reject(first.macID!, epoch: epoch))
        precondition(additions.reject(second.macID!, epoch: epoch))
        precondition(additions.merge(tablet, epoch: epoch, preview: false) == tablet)
        precondition(additions.add(red, to: empty, epoch: epoch) == nil)
        let full = LiveInk(strokes: Array(repeating: red, count: LiveInk.maximumStrokes))
        precondition(additions.add(first, to: full, epoch: epoch) == nil)
        let command = try JSONEncoder().encode(LiveStudioCommand(kind: "studio.macInk", epoch: epoch, stroke: first))
        precondition(LiveStudioCommand.read(command, epoch: epoch)?.stroke == first)
        precondition(LiveStudioCommand.read(command, epoch: UUID()) == nil)
        let echoed = try LiveDisplayInkUpdate.encode(local, isPreview: false)
        precondition(LiveDisplayInkUpdate.read(echoed)?.ink == local)

        let view = LiveMacInk.InkView(frame: CGRect(x: 0, y: 0, width: 32, height: 24))
        func raster() -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: 32 * 24 * 4)
            bytes.withUnsafeMutableBytes { data in
                let cg = CGContext(data: data.baseAddress, width: 32, height: 24, bitsPerComponent: 8,
                                   bytesPerRow: 128, space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
                view.draw(view.bounds)
                NSGraphicsContext.restoreGraphicsState()
            }
            return bytes
        }
        precondition(raster().allSatisfy { $0 == 0 })
        var phases = [LiveMacInk.EditPhase]()
        view.onEdit = { phase, _ in phases.append(phase) }
        let pixels = raster()
        precondition(stride(from: 3, to: pixels.count, by: 4).allSatisfy { pixels[$0] == 1 })
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: NSPoint(x: 12, y: 8), modifierFlags: [],
                               timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1,
                               clickCount: 1, pressure: 1)!
        }
        view.mouseUp(with: event(.leftMouseUp))
        view.mouseDown(with: event(.leftMouseDown))
        view.mouseDragged(with: event(.leftMouseDragged))
        view.cancelEditing()
        view.mouseUp(with: event(.leftMouseUp))
        view.mouseDown(with: event(.leftMouseDown))
        view.mouseUp(with: event(.leftMouseUp))
        precondition(phases == [.began, .changed, .cancelled, .began, .ended])
        phases.removeAll()
        view.mouseDown(with: event(.leftMouseDown))
        view.editingHeld = true
        view.mouseUp(with: event(.leftMouseUp))
        view.mouseDown(with: event(.leftMouseDown))
        view.mouseDragged(with: event(.leftMouseDragged))
        view.editingHeld = false
        view.mouseUp(with: event(.leftMouseUp))
        view.mouseDown(with: event(.leftMouseDown))
        view.mouseUp(with: event(.leftMouseUp))
        precondition(phases == [.began, .cancelled, .began, .ended])
        view.onEdit = nil
        view.snapshot = tablet
        let ink = raster()
        precondition(ink[3] == 0 && ink.max()! > 1)
        print("PASS simultaneous Mac and iPad marks, in-flight snapshots, acknowledgments, size limits, session fences, editing pixels, mouse cancellation and passive ink")
    }
}
