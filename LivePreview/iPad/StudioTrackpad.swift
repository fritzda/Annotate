import UIKit

@MainActor
final class StudioTrackpad: NSObject, LiveStudioFeature, UIPencilInteractionDelegate, UIGestureRecognizerDelegate {
    unowned let studio: LiveStudioPad
    let tools: [LiveStudioTool] = [.cursor]
    private let always = StudioPreference("trackpad.always", default: false)
    private let secondary = StudioPreference("trackpad.secondary", default: true)
    private let smart = StudioPreference("trackpad.smartZoom", default: true)
    private let rotate = StudioPreference("trackpad.rotation", default: true)
    private let pencilSecondary = StudioPreference("trackpad.pencilSecondary", default: false)
    private let recognizer = StudioTrackpadRecognizer(target: nil, action: nil)
    private let hover = UIHoverGestureRecognizer()
    private let pencil = UIPencilInteraction()
    private var grant: TrackpadGrant?
    private var accessStatus: TrackpadAccessStatus = .off
    private var requestedEpoch: UUID?
    private var resumeDrawingGestures = false
    private var epoch: UUID?
    private var sequence: UInt64 = 0
    private var activeTool: LiveStudioTool?
    private var isAlways = false
    private var taps = TrackpadTaps()
    private var tapTimer: Task<Void, Never>?
    private var lastPointer: (point: CGPoint, time: Double)?
    private var lastHover = -Double.infinity

    init(studio: LiveStudioPad) {
        self.studio = studio
        super.init()
        guard let board = studio.canvas.superview else { return }
        recognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        recognizer.requiresExclusiveTouchType = true
        recognizer.cancelsTouchesInView = true
        recognizer.delaysTouchesBegan = true
        recognizer.isEnabled = false
        recognizer.delegate = self
        recognizer.eventHandler = { [weak self] in self?.send($0, at: $1, id: $2, dx: $3, dy: $4) }
        recognizer.tapHandler = { [weak self] in self?.tapped($0, at: $1) }
        board.addGestureRecognizer(recognizer)
        hover.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        hover.addTarget(self, action: #selector(hovered))
        board.addGestureRecognizer(hover)
        pencil.delegate = self
        board.addInteraction(pencil)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // While drawing, this recognizer receives only fingers. A two-finger gesture
        // can stay active for the entire Pencil stroke on the same display board.
        gestureRecognizer === recognizer && !recognizer.cursor && other === studio.canvas.drawingGestureRecognizer
    }

    func receive(_ command: LiveStudioCommand) -> Bool {
        guard command.kind == "studio.trackpadGrant" else { return false }
        guard command.epoch == studio.controller.activeDisplayEpoch else { return true }
        var allowed: TrackpadGrant?
        if command.flag == true, let data = command.payload, data.count <= 1024,
           let decoded = try? JSONDecoder().decode(TrackpadGrant.self, from: data),
           !decoded.app.isEmpty, decoded.app.utf8.count <= 512 {
            allowed = decoded
        }
        // A Mac-side checkbox and an iPad request can cross. Preserve input sequence and any held button.
        if let allowed, epoch == command.epoch, grant?.id == allowed.id { return true }
        invalidateTouches()
        grant = allowed
        accessStatus = .off
        if command.flag == false, let data = command.payload, data.count <= 64 {
            accessStatus = (try? JSONDecoder().decode(TrackpadAccessStatus.self, from: data)) ?? .off
        }
        let keptOff = accessStatus == .declined || accessStatus == .disabled
        if command.flag == false, accessStatus == .off || keptOff { resumeDrawingGestures = false }
        epoch = command.epoch
        requestedEpoch = studio.controller.cursorVideoStatus != nil && !keptOff ? nil : command.epoch
        sequence = 0
        studio.refresh()
        return true
    }

    /// Tapping Cursor again retries a lost request. Ordinary layout and video refreshes stay idempotent.
    func cursorSelected() {
        if grant == nil { requestedEpoch = nil }
    }

    func refresh() {
        let wasCursor = activeTool == .cursor
        let sameEpoch = epoch == studio.controller.activeDisplayEpoch
        let currentPicture = studio.controller.cursorVideoStatus == nil
        let enabled = sameEpoch && currentPicture && studio.ready && studio.showsDesktop && studio.tool != .laser && grant != nil &&
            (studio.tool == .cursor || always.value)
        if !sameEpoch || activeTool != studio.tool || isAlways != always.value || !enabled && recognizer.isEnabled {
            invalidateTouches()
        }
        let lostApproval = !currentPicture && (grant != nil || accessStatus == .requesting || accessStatus == .awaitingApproval ||
                                                accessStatus == .accessibility || accessStatus == .resumeVideo)
        if !sameEpoch { resumeDrawingGestures = false }
        else if lostApproval { resumeDrawingGestures = always.value }
        if !sameEpoch || lostApproval {
            grant = nil
            accessStatus = .off
            requestedEpoch = nil
            epoch = studio.controller.activeDisplayEpoch
        }
        if currentPicture, studio.ready, studio.showsDesktop, studio.tool != .laser, let epoch, grant == nil, requestedEpoch != epoch,
           studio.tool == .cursor || always.value && (!isAlways || resumeDrawingGestures) {
            resumeDrawingGestures = false
            requestedEpoch = epoch
            accessStatus = .requesting
            studio.send("trackpadRequest")
        }
        activeTool = studio.tool
        isAlways = always.value
        let cursor = studio.tool == .cursor
        if cursor {
            let message = studio.showsDesktop
                ? (grant.map { "Cursor · " + $0.app + " · Select a drawing tool to annotate" } ?? accessGuidance)
                : "Choose Live Mac Display to use the cursor"
            studio.controller.showCursorStatus(message)
        } else if wasCursor { studio.controller.showCursorStatus(nil) }
        if recognizer.cursor != cursor || recognizer.allowedTouchTypes.isEmpty {
            recognizer.cursor = cursor
            recognizer.allowedTouchTypes = (cursor ? [UITouch.TouchType.direct, .pencil] : [.direct]).map {
                NSNumber(value: $0.rawValue)
            }
        }
        recognizer.rotation = rotate.value
        if recognizer.isEnabled != enabled { recognizer.isEnabled = enabled }
        hover.isEnabled = cursor && enabled
        pencil.isEnabled = cursor && enabled && pencilSecondary.value
    }

    enum Option: CaseIterable {
        case secondaryClick, smartZoom, rotation, pencilClick

        var title: String {
            switch self {
            case .secondaryClick: "Secondary click"
            case .smartZoom: "Smart Zoom"
            case .rotation: "Rotate in Preview"
            case .pencilClick: "Pencil secondary click"
            }
        }

        var detail: String {
            switch self {
            case .secondaryClick: "Tap with two fingers."
            case .smartZoom: "Double-tap with two fingers to change the app’s zoom."
            case .rotation: "Turn two fingers to rotate a quarter turn."
            case .pencilClick: "Double-tap a compatible Apple Pencil at the last cursor position."
            }
        }
    }

    var controlledApp: String? { grant?.app }
    var accessGuidance: String { studio.controller.cursorVideoStatus ?? accessStatus.guidance }
    var gesturesWhileDrawing: Bool {
        get { always.value }
        set {
            invalidateTouches()
            always.value = newValue
            studio.refresh()
        }
    }

    private func preference(for option: Option) -> StudioPreference<Bool> {
        switch option {
        case .secondaryClick: secondary
        case .smartZoom: smart
        case .rotation: rotate
        case .pencilClick: pencilSecondary
        }
    }

    subscript(option: Option) -> Bool {
        get { preference(for: option).value }
        set {
            invalidateTouches()
            preference(for: option).value = newValue
            studio.refresh()
        }
    }

    private func invalidateTouches() {
        recognizer.invalidate()
        tapTimer?.cancel()
        taps = TrackpadTaps()
        lastPointer = nil
    }

    @objc private func hovered() {
        let now = CACurrentMediaTime()
        guard hover.state == .began || hover.state == .changed, now - lastHover >= 1.0 / 40 else { return }
        lastHover = now
        send(.move, at: hover.location(in: recognizer.view))
    }

    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        guard pencil.isEnabled, let pointer = lastPointer, CACurrentMediaTime() - pointer.time < 2 else { return }
        send(.secondary, at: pointer.point)
    }

    private func tapped(_ fingers: Int, at point: CGPoint) {
        tapTimer?.cancel()
        for result in taps.tap(fingers, point, at: CACurrentMediaTime(), secondary: secondary.value, smart: smart.value) {
            send(result.action, at: result.point)
        }
        if taps.waiting {
            tapTimer = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                guard let self, let result = taps.finish(secondary: secondary.value) else { return }
                send(result.action, at: result.point)
            }
        }
    }

    private func send(_ action: TrackpadAction, at point: CGPoint, id: UUID = UUID(), dx: Double = 0, dy: Double = 0) {
        guard studio.ready, action == .cancel || studio.controller.cursorVideoStatus == nil,
              let grant, let epoch, epoch == studio.controller.activeDisplayEpoch,
              let bounds = recognizer.view?.bounds,
              let input = TrackpadInput(action: action, at: point, in: bounds, grant: grant.id, gesture: id,
                                        sequence: sequence + 1, dx: dx, dy: dy),
              let bytes = try? JSONEncoder().encode(input) else { return }
        if action == .move || action == .click { lastPointer = (point, CACurrentMediaTime()) }
        sequence = input.sequence
        studio.send("trackpad", payload: bytes)
    }
}
