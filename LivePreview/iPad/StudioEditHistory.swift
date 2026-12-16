import PencilKit
import UIKit

@MainActor
final class StudioEditHistory: LiveStudioFeature {
    private unowned let studio: LiveStudioPad
    private let undoButton = UIButton(type: .system)
    private let redoButton = UIButton(type: .system)
    private var epoch: UUID?
    private var status: LiveHistoryStatus?
    private var requestID: UUID?
    private var queued: [LiveHistoryAction] = []
    private var waitForGesture: Task<Void, Never>?
    var available: Bool { studio.ready && epoch == studio.controller.activeDisplayEpoch && status != nil }
    var isReplaying: Bool { requestID != nil }
    var hasPendingActions: Bool { isReplaying || !queued.isEmpty }
    var canUndo: Bool { available && status?.allows(.undo) == true }
    var canRedo: Bool { available && status?.allows(.redo) == true }

    init(studio: LiveStudioPad) {
        self.studio = studio
        for (button, title, symbol, action) in [
            (undoButton, "Undo", "arrow.uturn.backward", LiveHistoryAction.undo),
            (redoButton, "Redo", "arrow.uturn.forward", LiveHistoryAction.redo)
        ] {
            button.setImage(UIImage(systemName: symbol), for: .normal)
            button.accessibilityLabel = title
            button.accessibilityIdentifier = "studio." + action.rawValue
            button.isEnabled = false
            button.addAction(UIAction { [weak self] _ in self?.request(action) }, for: .touchUpInside)
        }
        studio.surface.canvas.sharedManager.history = self
    }

    func toolbarButtons() -> [UIButton] { [undoButton, redoButton] }
    func undo() { request(.undo) }
    func redo() { request(.redo) }

    func slideChanged() {
        cancelRequests()
        if status != nil { status = LiveHistoryStatus(undoCount: 0, redoCount: 0) }
    }

    private func cancelRequests() {
        requestID = nil
        queued.removeAll()
        waitForGesture?.cancel()
        waitForGesture = nil
    }

    func refresh() {
        let current = studio.ready ? studio.controller.activeDisplayEpoch : nil
        if current != epoch {
            cancelRequests()
            status = nil
            epoch = current
            if let current {
                send(LiveStudioCommand(kind: "studio.historyReady", epoch: current,
                                       payload: try? JSONEncoder().encode(studio.controller.retainedNativeRevisions)))
            }
        }
        undoButton.isEnabled = canUndo
        redoButton.isEnabled = canRedo
    }

    func sendRetainedRevisions() {
        guard available, let epoch else { return }
        send(LiveStudioCommand(kind: "studio.historyRetained", epoch: epoch,
                               payload: try? JSONEncoder().encode(studio.controller.retainedNativeRevisions)))
    }

    func request(_ action: LiveHistoryAction) {
        guard available, !studio.slideInkHeld, queued.count < 512 else { return }
        queued.append(action)
        drain()
    }

    private func drain() {
        guard available, let epoch, requestID == nil, !queued.isEmpty else { return }
        if studio.hasUnfinishedGesture {
            // A request from the Mac can arrive between a Pencil down and PencilKit's final
            // drawing callback. Let the gesture finish as a single edit before sending undo.
            guard waitForGesture == nil else { return }
            waitForGesture = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
                guard let self else { return }
                waitForGesture = nil
                drain()
            }
            return
        }
        let action = queued.removeFirst()
        let id = UUID()
        requestID = id
        studio.input.synchronize()
        studio.refresh()
        send(LiveStudioCommand(kind: "studio.historyStep", epoch: epoch, historyAction: action, requestID: id))
    }

    func receive(_ command: LiveStudioCommand) -> Bool {
        guard studio.ready, epoch == command.epoch else { return false }
        switch command.kind {
        case "studio.historyStatus":
            guard let value = command.historyStatus else { return false }
            status = value
        case "studio.historyInvoke":
            guard let action = command.historyAction, action == .undo || action == .redo else { return false }
            request(action)
        case "studio.historyResult":
            guard let id = command.requestID, requestID == id, let drawing = command.historyDrawing,
                  let value = command.historyStatus, let doc = studio.controller.activeDisplayDocumentID else { return false }
            studio.controller.restoreDrawing(drawing, document: doc)
            status = value
            // The Mac ignores stale snapshots, including Mac-stroke acknowledgements that
            // crossed this result, up to this reliable boundary on the guest's stream.
            send(LiveStudioCommand(kind: "studio.historyApplied", epoch: command.epoch, requestID: id))
            requestID = nil
            studio.refresh()
            drain()
        default: return false
        }
        refresh()
        return true
    }

    private func send(_ command: LiveStudioCommand) {
        if let bytes = try? JSONEncoder().encode(command) { studio.controller.sendFeatureControl(bytes) }
    }
}

/// PencilKit's picker, the hardware keyboard and UIKit editing gestures all consult the
/// canvas's undo manager. Expose the same document history as the two palette buttons.
@MainActor
final class LiveHistoryCanvas: PKCanvasView {
    let sharedManager = SharedInkUndoManager()

    override var undoManager: UndoManager? {
        sharedManager.history?.available == true ? sharedManager : super.undoManager
    }

    func discardNativeUndoHistory() { super.undoManager?.removeAllActions() }
}

final class SharedInkUndoManager: UndoManager {
    @MainActor weak var history: StudioEditHistory?

    override var canUndo: Bool { MainActor.assumeIsolated { history?.canUndo == true } }
    override var canRedo: Bool { MainActor.assumeIsolated { history?.canRedo == true } }
    override func undo() { MainActor.assumeIsolated { history?.undo() } }
    override func redo() { MainActor.assumeIsolated { history?.redo() } }

    override init() {
        super.init()
        // PencilKit may register its own actions when this responder is active. Only the
        // host timeline executes them, so keep the platform's incidental stack bounded.
        levelsOfUndo = 1
    }
}
