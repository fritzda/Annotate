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
        try checkSlideChanges()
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

    private static func checkSlideChanges() throws {
        var session = HostDisplaySession()
        let projector = session.authorize(display(1)), other = session.authorize(display(2))
        let empty = LiveInk(strokes: []), ink = LiveInk(strokes: [mark(17)], nativeRevision: UUID())
        precondition(session.select(other) && session.replaceActiveDrawing(ink))
        precondition(session.select(projector))
        let epoch = session.epoch
        precondition(session.beginSlide(epoch: epoch) == nil)
        let acknowledgement = try LiveDisplayControl.acknowledge(display: projector, epoch: epoch, supportsInkReset: true).encode()
        guard case let .acknowledge(handle, accepted, _, supports) = try LiveDisplayControl.decode(acknowledgement) else {
            fatalError("The iPad did not announce its ink reset support")
        }
        precondition(supports && session.acknowledge(display: handle, epoch: accepted, supportsInkReset: supports))
        precondition(session.replaceActiveDrawing(ink) && session.replaceActiveDrawing(empty) && session.moveHistory(.undo))
        precondition(session.active!.history.status == .init(undoCount: 1, redoCount: 1))

        func resetID(_ control: LiveDisplayControl?) throws -> UUID {
            guard let bytes = try control?.encode(), case let .resetInk(target, id) = try LiveDisplayControl.decode(bytes),
                  target == epoch else { fatalError("The iPad's current canvas must be reset, even when only the iPad has ink") }
            return id
        }
        let first = try resetID(session.beginSlide(epoch: epoch))
        precondition(session.active?.drawing == empty && session.active?.history.retainedBytes == 0)
        precondition(!session.moveHistory(.undo) && !session.moveHistory(.redo))
        precondition(session.active?.descriptor.id == projector && session.isAcknowledged(epoch: epoch))
        precondition(!session.acceptsInk(epoch: epoch))

        // A second slide transition arrives before the first iPad reset acknowledgement.
        let second = try resetID(session.beginSlide(epoch: epoch))
        precondition(first != second && !session.appliedInkReset(epoch: epoch, requestID: first))
        precondition(!session.appliedInkReset(epoch: UUID(), requestID: second) && !session.acceptsInk(epoch: epoch))
        for kind in ["studio.draft", "studio.macInkDeclined", "studio.clear", "studio.historyStep", "studio.historyApplied", "studio.historyRetained"] {
            precondition(LiveStudioCommand(kind: kind, epoch: epoch).waitsForInkReset)
        }
        precondition(!LiveStudioCommand(kind: "studio.slideStep", epoch: epoch).waitsForInkReset)
        precondition(!LiveStudioCommand(kind: "studio.historyReady", epoch: epoch).waitsForInkReset)
        let reply = try LiveDisplayControl.inkResetApplied(epoch: epoch, requestID: second).encode()
        guard case let .inkResetApplied(replyEpoch, id) = try LiveDisplayControl.decode(reply) else { fatalError("Missing ink receipt") }
        precondition(session.appliedInkReset(epoch: replyEpoch, requestID: id) && session.acceptsInk(epoch: epoch))
        precondition(!session.appliedInkReset(epoch: replyEpoch, requestID: id))
        precondition(session.replaceActiveDrawing(ink) && session.moveHistory(.undo) && session.active?.drawing == empty)
        precondition(!session.moveHistory(.undo))

        let disconnected = try resetID(session.beginSlide(epoch: epoch))
        session.rotateEpoch()
        precondition(!session.appliedInkReset(epoch: epoch, requestID: disconnected) && session.active?.drawing == empty)
        precondition(session.select(other) && session.active?.drawing == ink && session.active?.history.status.undoCount == 1)
        let oldEpoch = session.epoch
        precondition(session.acknowledge(display: other, epoch: oldEpoch))
        guard case let .activate(legacyHandle, newEpoch, baseline) = session.beginSlide(epoch: oldEpoch) else {
            fatalError("An older iPad must receive a compatible empty baseline")
        }
        precondition(legacyHandle == other && newEpoch != oldEpoch && baseline == empty && !session.acceptsInk(epoch: oldEpoch))
        precondition(session.acknowledge(display: other, epoch: newEpoch) && !session.moveHistory(.undo))
        print("PASS slide reset, stale and duplicate receipts, rapid changes, independent video and ink, undo boundary and older iPads")
    }
}
