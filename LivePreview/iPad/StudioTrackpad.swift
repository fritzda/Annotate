import UIKit

@MainActor
final class StudioTrackpad: NSObject, LiveStudioFeature, UIPencilInteractionDelegate {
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
        recognizer.eventHandler = { [weak self] in self?.send($0, at: $1, id: $2, dx: $3, dy: $4) }
        recognizer.tapHandler = { [weak self] in self?.tapped($0, at: $1) }
        board.addGestureRecognizer(recognizer)
        studio.canvas.drawingGestureRecognizer.require(toFail: recognizer)
        hover.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        hover.addTarget(self, action: #selector(hovered))
        board.addGestureRecognizer(hover)
        pencil.delegate = self
        board.addInteraction(pencil)
    }

    func receive(_ command: LiveStudioCommand) -> Bool {
        guard command.kind == "studio.trackpadGrant" else { return false }
        invalidateTouches()
        grant = nil
        if command.flag == true, let data = command.payload, data.count <= 256,
           let allowed = try? JSONDecoder().decode(TrackpadGrant.self, from: data), allowed.app.utf8.count <= 100 {
            grant = allowed
        }
        epoch = command.epoch
        sequence = 0
        studio.refresh()
        return true
    }

    func refresh() {
        let wasCursor = activeTool == .cursor
        let sameEpoch = epoch == studio.controller.activeDisplayEpoch
        let enabled = sameEpoch && studio.ready && studio.showsDesktop && grant != nil && (studio.tool == .cursor || always.value)
        if !sameEpoch || activeTool != studio.tool || isAlways != always.value || !enabled && recognizer.isEnabled {
            invalidateTouches()
        }
        if !sameEpoch { grant = nil; epoch = studio.controller.activeDisplayEpoch }
        activeTool = studio.tool
        isAlways = always.value
        let cursor = studio.tool == .cursor
        if cursor {
            let message = studio.showsDesktop
                ? (grant.map { "Cursor · " + $0.app } ?? "On the Mac, enable “Allow iPad cursor on this display”")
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

    func items(in section: StudioMenuSection) -> [UIMenuElement] {
        guard section == .settings else { return [] }
        let status = UIAction(title: grant.map { "Controlling " + $0.app } ?? "Mac control is off", attributes: .disabled) { _ in }
        status.subtitle = "Use the Mac status menu to allow this display or its frontmost window."
        let mode = UIMenu(title: "Gestures", options: .displayInline, children: [
            option("Cursor Only", subtitle: "Use gestures with the Mac cursor tool.", on: !always.value) { self.always.value = false },
            option("Always On", subtitle: "Also use multi-finger gestures while drawing.", on: always.value) { self.always.value = true }
        ])
        let gestures = UIMenu(title: "Gestures", options: .displayInline, children: [
            toggle("Two-finger secondary click", "Tap once with two fingers.", secondary),
            toggle("Smart Zoom", "Double-tap with two fingers to toggle one app zoom step.", smart),
            toggle("Rotate in Preview", "Twist two fingers to rotate a quarter turn.", rotate),
            toggle("Pencil double-tap secondary click", "Use the most recent cursor position with a compatible Pencil.", pencilSecondary)
        ])
        return [UIMenu(title: "Trackpad gestures", image: UIImage(systemName: "hand.draw"), children: [status, mode, gestures])]
    }

    private func toggle(_ title: String, _ subtitle: String, _ pref: StudioPreference<Bool>) -> UIAction {
        option(title, subtitle: subtitle, on: pref.value) { pref.value.toggle() }
    }

    private func option(_ title: String, subtitle: String, on: Bool, change: @escaping @MainActor () -> Void) -> UIAction {
        let action = UIAction(title: title, state: on ? .on : .off) { [weak self] _ in
            self?.invalidateTouches()
            change()
            self?.studio.refresh()
        }
        action.subtitle = subtitle
        return action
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
        guard studio.ready, let grant, epoch == studio.controller.activeDisplayEpoch,
              let bounds = recognizer.view?.bounds, bounds.width > 0, bounds.height > 0,
              point.x.isFinite, point.y.isFinite else { return }
        let u = max(0, min(1, (point.x - bounds.minX) / bounds.width))
        let v = max(0, min(1, (point.y - bounds.minY) / bounds.height))
        if action == .move || action == .click { lastPointer = (point, CACurrentMediaTime()) }
        sequence += 1
        let input = TrackpadInput(grant: grant.id, gesture: id, sequence: sequence, action: action, u: u, v: v, dx: dx, dy: dy)
        if let data = try? JSONEncoder().encode(input) { studio.send("trackpad", payload: data) }
    }
}
