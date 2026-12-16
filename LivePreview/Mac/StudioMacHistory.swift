import AppKit

@MainActor
final class StudioMacHistory: NSObject, LiveStudioMacFeature {
    private unowned let studio: LiveStudioMac
    private var peerEpoch: UUID?
    private var pendingRequest: UUID?
    private var lastStatus: LiveHistoryStatus?
    private let undoButton = NSButton()
    private let redoButton = NSButton()
    var buttons: [NSButton] { [undoButton, redoButton] }
    var waitingForReplay: Bool { pendingRequest != nil }

    required init(studio: LiveStudioMac) {
        self.studio = studio
        super.init()
        for (button, title, symbol, action) in [
            (undoButton, "Undo", "arrow.uturn.backward", #selector(undo)),
            (redoButton, "Redo", "arrow.uturn.forward", #selector(redo))
        ] {
            button.bezelStyle = .texturedRounded
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            button.imagePosition = .imageOnly
            button.setAccessibilityLabel(title)
            button.toolTip = title
            button.target = self
            button.action = action
            button.isEnabled = false
        }
    }

    @objc func undo() { request(.undo) }
    @objc func redo() { request(.redo) }

    private func request(_ action: LiveHistoryAction) {
        guard !studio.host.slideInkHeld, let epoch = studio.host.activeDisplayEpoch, studio.link != nil,
              studio.host.activeHistory?.status.allows(action) == true else { return }
        if peerEpoch == epoch {
            // Both buttons go through the guest's ordered ink stream. A stroke finishing on
            // the iPad must precede the undo, even when the click came from the Mac.
            send(LiveStudioCommand(kind: "studio.historyInvoke", epoch: epoch, historyAction: action))
        } else if let drawing = studio.host.performHistory(action) {
            studio.host.reannounceDrawing(drawing)
        }
    }

    func displayChanged() {
        if peerEpoch != studio.host.activeDisplayEpoch || studio.link == nil {
            peerEpoch = nil
            pendingRequest = nil
            lastStatus = nil
        }
        drawingChanged()
    }

    func drawingChanged() {
        let status = studio.host.activeHistory?.status
        let live = studio.link != nil && studio.host.activeDisplayEpoch != nil
        undoButton.isEnabled = live && status?.allows(.undo) == true
        redoButton.isEnabled = live && status?.allows(.redo) == true
        guard live, let epoch = peerEpoch, let status, !waitingForReplay, status != lastStatus else { return }
        lastStatus = status
        send(LiveStudioCommand(kind: "studio.historyStatus", epoch: epoch, historyStatus: status))
    }

    func slideChanged() {
        pendingRequest = nil
        // The reset itself sets both ends to zero. The next real edit publishes its new count.
        lastStatus = studio.host.activeHistory?.status
        drawingChanged()
    }

    func receive(_ command: LiveStudioCommand) -> Bool {
        let epoch = command.epoch
        switch command.kind {
        case "studio.historyReady", "studio.historyRetained":
            guard command.kind == "studio.historyReady" || peerEpoch == epoch,
                  let payload = command.payload, let revisions = try? JSONDecoder().decode([UUID].self, from: payload),
                  revisions.count <= 2048 else { return false }
            peerEpoch = epoch
            if command.kind == "studio.historyReady" { lastStatus = nil }
            studio.host.activeHistory?.limitNativeHistory(to: Set(revisions))
            drawingChanged()
        case "studio.historyStep":
            guard peerEpoch == epoch, pendingRequest == nil, let id = command.requestID, let action = command.historyAction else { return false }
            pendingRequest = id
            guard let drawing = studio.host.performHistory(action), let status = studio.host.activeHistory?.status else {
                pendingRequest = nil
                return false
            }
            lastStatus = status
            send(LiveStudioCommand(kind: "studio.historyResult", epoch: epoch, historyStatus: status, historyDrawing: drawing, requestID: id))
        case "studio.historyApplied":
            guard peerEpoch == epoch, let id = command.requestID, pendingRequest == id else { return false }
            pendingRequest = nil
            drawingChanged()
        default: return false
        }
        return true
    }

    private func send(_ command: LiveStudioCommand) {
        if let bytes = try? JSONEncoder().encode(command) { studio.link?.sendControl(bytes) }
    }
}
