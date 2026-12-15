import UIKit

@MainActor
final class StudioLaser: LiveStudioFeature {
    let tools: [LiveStudioTool] = [.laser]
    private unowned let studio: LiveStudioPad
    private let transmit: (Data, Bool) -> Void
    private var contactEpoch: UUID?
    private var point: LiveInkPoint?
    private var sequence: UInt64 = 0
    private var updates: Task<Void, Never>?

    convenience init(studio: LiveStudioPad) {
        self.init(studio: studio) { [weak controller = studio.controller] bytes, preview in
            controller?.sendFeatureControl(bytes, preview: preview)
        }
    }

    init(studio: LiveStudioPad, transmit: @escaping (Data, Bool) -> Void) {
        self.studio = studio
        self.transmit = transmit
    }

    func refresh() {
        if !studio.ready || studio.tool != .laser || studio.replayingHistory || contactEpoch != studio.controller.activeDisplayEpoch {
            cancel()
        }
    }

    func track(_ phase: UITouch.Phase, at location: CGPoint, type: UITouch.TouchType) {
        guard type == .pencil || type == .direct else { return }
        if phase == .ended || phase == .cancelled { cancel(); return }
        guard phase == .began || phase == .moved, studio.ready, studio.tool == .laser, !studio.replayingHistory,
              let epoch = studio.controller.activeDisplayEpoch else { return }
        if phase == .began { cancel(); contactEpoch = epoch }
        guard contactEpoch == epoch else { return }
        let bounds = studio.touchView.bounds
        guard bounds.width > 0, bounds.height > 0,
              (bounds.minX...bounds.maxX).contains(location.x), (bounds.minY...bounds.maxY).contains(location.y) else {
            // The primary contact can cross the letterbox and return without lifting.
            hide()
            return
        }
        let normalized = CanvasInk.point(CGPoint(x: location.x - bounds.minX, y: location.y - bounds.minY), in: bounds.size)
        let beginning = point == nil
        point = normalized
        studio.touchView.laserPoint = normalized
        if beginning {
            send(.begin)
            updates = Task { [weak self] in
                var sent = normalized
                var lastSend = ContinuousClock.now
                while true {
                    do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
                    guard let self, let point, contactEpoch == epoch else { return }
                    let now = ContinuousClock.now
                    guard point != sent || now - lastSend >= .milliseconds(200) else { continue }
                    send(.move)
                    sent = point
                    lastSend = now
                }
            }
        }
    }

    private func cancel() {
        hide()
        contactEpoch = nil
    }

    private func hide() {
        updates?.cancel()
        updates = nil
        guard point != nil else { return }
        point = nil
        studio.touchView.laserPoint = nil
        send(.end)
    }

    private func send(_ phase: LiveLaserUpdate.Phase) {
        guard let contactEpoch, contactEpoch == studio.controller.activeDisplayEpoch else { return }
        sequence += 1
        let update = LiveLaserUpdate(phase: phase, sequence: sequence, point: point)
        let command = LiveStudioCommand(kind: "studio.laser", epoch: contactEpoch, laser: update)
        guard let bytes = try? JSONEncoder().encode(command) else { return }
        transmit(bytes, phase == .move)
    }
}
