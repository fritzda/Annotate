import AppKit

@main private enum EditHistoryChecks {
    private static func mark(_ index: Int, macID: UUID? = nil) -> LiveInkStroke {
        let p = LiveInkPoint(x: Double(index % 256) / 256, y: 0.5)
        return LiveInkStroke(points: [p,p], width: 0.02, color: [1,0,0,1], shape: .line, macID: macID)
    }

    private static func display(_ id: UInt32) -> HostDisplayGrant {
        let frame = CGRect(x: Int(id) * 800, y: 0, width: 800, height: 600)
        return HostDisplayGrant(id: id, uuid: String(id), name: "Display", mode: 1, frame: frame,
                                quartzBounds: frame, pixels: frame.size, backingScale: 1, rotation: 0)
    }

    static func main() throws {
        var session = HostDisplaySession()
        let a = session.authorize(display(1)), b = session.authorize(display(2))
        precondition(session.select(a))
        let empty = LiveInk(strokes: [])
        let native = UUID()
        var states = [empty]
        for index in 0..<240 {
            let ink = LiveInk(strokes: states.last!.strokes + [mark(index)], nativeRevision: native)
            precondition(session.replaceActiveDrawing(ink))
            precondition(!session.replaceActiveDrawing(ink))
            states.append(ink)
        }
        precondition(session.select(b))
        let mac = mark(7, macID: UUID())
        precondition(session.replaceActiveDrawing(LiveInk(strokes: [mac])))
        precondition(session.select(a))
        session.rotateEpoch()
        for state in states.dropLast().reversed() {
            precondition(session.moveHistory(.undo) && session.active?.drawing == state)
        }
        precondition(!session.moveHistory(.undo))
        for state in states.dropFirst() {
            precondition(session.moveHistory(.redo) && session.active?.drawing == state)
        }
        precondition(!session.moveHistory(.redo))
        session.clearAuthorizedDrawings()
        precondition(session.active?.drawing == empty && session.moveHistory(.undo))
        precondition(session.active?.drawing == states.last)
        precondition(session.select(b) && session.active?.drawing == empty && session.moveHistory(.undo))
        precondition(session.active?.drawing.strokes == [mac] && session.moveHistory(.undo))
        let restored = LiveInk(strokes: [mark(3),mark(9)], nativeRevision: UUID())
        precondition(session.replaceActiveDrawing(restored) && !session.moveHistory(.redo))
        precondition(session.moveHistory(.undo) && session.moveHistory(.redo))
        precondition(session.active?.drawing == restored)
        var additions = MacInkAdditions()
        let shared = LiveInkHistory()
        let epoch = UUID(), local = mark(99, macID: UUID())
        let pencil = LiveInk(strokes: [mark(4)], nativeRevision: UUID())
        shared.record(pencil)
        shared.record(additions.add(local, to: shared.drawing, epoch: epoch)!)
        let nativeEdit = LiveInk(strokes: [mark(5)], nativeRevision: UUID())
        let merged = additions.merge(nativeEdit, epoch: epoch, preview: false)
        precondition(merged.nativeRevision == nativeEdit.nativeRevision && merged.strokes.last?.macID == local.macID)
        shared.record(merged)
        precondition(!shared.record(additions.merge(merged, epoch: epoch, preview: false)))
        let erased = LiveInk(strokes: [local])
        shared.record(erased)
        precondition(shared.move(.undo) && shared.drawing == merged)
        precondition(shared.move(.undo) && shared.drawing.strokes == pencil.strokes + [local])
        precondition(shared.move(.redo) && shared.drawing == merged)
        shared.discardMacStroke(local.macID!)
        precondition(shared.drawing == nativeEdit && shared.move(.undo) && shared.drawing == pencil)
        precondition(shared.move(.redo) && shared.drawing == nativeEdit)
        shared.limitNativeHistory(to: [nativeEdit.nativeRevision!])
        precondition(!shared.move(.undo))

        let bounded = LiveInkHistory(maxChanges: 4, maxBytes: 1150)
        for index in 0..<10 {
            bounded.record(LiveInk(strokes: [mark(index)]))
            precondition(bounded.retainedBytes <= 1150 && bounded.status.undoCount <= 4)
        }
        let count = bounded.status.undoCount
        precondition(count > 0 && count < 4)
        for _ in 0..<count { precondition(bounded.move(.undo)) }
        precondition(!bounded.move(.undo))
        precondition(bounded.move(.redo))
        bounded.record(empty)
        precondition(!bounded.move(.redo))

        let result = LiveStudioCommand(kind: "studio.historyResult", epoch: epoch,
                                       historyStatus: shared.status, historyDrawing: nativeEdit, requestID: UUID())
        let commandBytes = try JSONEncoder().encode(result)
        precondition(LiveStudioCommand.read(commandBytes, epoch: epoch)?.historyDrawing == nativeEdit)
        precondition(LiveStudioCommand.read(commandBytes, epoch: UUID()) == nil)
        let wire = try LiveDisplayInkUpdate.encode(restored, isPreview: false)
        precondition(LiveDisplayInkUpdate.read(wire)?.ink == restored)
        print("PASS 240 shared undo/redo steps, display isolation, reconnect, clear all, branching, restore and native identities")
    }
}
