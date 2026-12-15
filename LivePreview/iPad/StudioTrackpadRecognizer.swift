import UIKit
import UIKit.UIGestureRecognizerSubclass

/// The display board owns these touches. Its letterboxing, toolbar and native pickers remain outside the recognizer.
@MainActor
final class StudioTrackpadRecognizer: UIGestureRecognizer {
    var cursor = false
    var rotation = true
    var eventHandler: ((TrackpadAction, CGPoint, UUID, Double, Double) -> Void)?
    var tapHandler: ((Int, CGPoint) -> Void)?
    private var fingers: [UITouch] = []
    private var peak = 0
    private var start = CGPoint.zero
    private var position = CGPoint.zero
    private var pair: TrackpadPair?
    private var moved = false
    private var held = false
    private var lifting = false
    private var gesture = UUID()
    private var clock: Task<Void, Never>?
    private var beganAt: TimeInterval = 0
    private var lastMove = -Double.infinity

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if fingers.isEmpty { beganAt = event.timestamp }
        fingers.append(contentsOf: touches)
        guard !lifting, fingers.count <= 3 else { cancelGroup(); return }
        clock?.cancel()
        if held { release(.cancel) }
        peak = fingers.count
        let center = centroid()
        start = center
        position = center
        switch peak {
        case 1:
            if cursor {
                state = .began
                emit(.move)
            }
            startSingleTimer()
        case 2:
            if state == .possible { state = .began }
            pair = TrackpadPair(fingers[0].location(in: view), fingers[1].location(in: view))
        case 3:
            if pair?.moved == true { cancelGroup(); return }
            if state == .possible { state = .began }
            pair = nil
        default: break
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard !lifting, !fingers.isEmpty else { return }
        position = centroid()
        let travel = hypot(position.x - start.x, position.y - start.y)
        switch peak {
        case 1:
            if travel > 6 {
                moved = true
                if !held { clock?.cancel() }
                guard cursor else { state = .failed; return }
            }
            guard cursor, event.timestamp - lastMove >= 1.0 / 40 else { return }
            lastMove = event.timestamp
            emit(held ? .dragMove : .move)
        case 2:
            guard event.timestamp - lastMove >= 1.0 / 40 else { return }
            lastMove = event.timestamp
            updatePair()
        case 3: moved = moved || travel > 9
        default: break
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        clock?.cancel()
        if !lifting {
            position = centroid()
            if peak == 2 { updatePair() }
            if peak == 1 {
                moved = moved || hypot(position.x - start.x, position.y - start.y) > 6
                // The last touch sample often lands inside the move throttle.
                if cursor, moved, !held { emit(.move) }
            }
            if held { release(.dragEnd); moved = true }
            lifting = true
        }
        fingers.removeAll { touches.contains($0) }
        guard fingers.isEmpty else { return }
        if peak == 3 {
            let dx = position.x - start.x, dy = position.y - start.y
            if abs(dx) >= 52, abs(dx) > abs(dy) * 1.5 { emit(dx > 0 ? .back : .forward) }
        } else if !moved, pair?.moved != true, event.timestamp - beganAt < 0.36, cursor || peak == 2 {
            tapHandler?(peak, position)
        }
        state = state == .possible ? .failed : .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { cancelGroup() }

    func invalidate() {
        clock?.cancel()
        if held { release(.cancel) }
        isEnabled = false
    }

    override func reset() {
        super.reset()
        clock?.cancel()
        if held { release(.cancel) }
        fingers = []
        peak = 0
        moved = false
        lifting = false
        pair = nil
        gesture = UUID()
        lastMove = -.infinity
    }

    private func updatePair() {
        guard fingers.count == 2,
              let output = pair?.update(fingers[0].location(in: view), fingers[1].location(in: view), rotation: rotation) else { return }
        switch output {
        case let .scroll(dx, dy):
            // A wheel belongs to the view under the initial two-finger contact.
            eventHandler?(.scroll, start, gesture, dx, dy)
        case .action(let action): emit(action)
        }
    }

    private func cancelGroup() {
        clock?.cancel()
        if held { release(.cancel) }
        lifting = true
        moved = true
        state = state == .possible ? .failed : .cancelled
    }

    private func startSingleTimer() {
        clock = Task { [weak self] in
            guard let delay = self?.cursor else { return }
            do { try await Task.sleep(for: .milliseconds(delay ? 360 : 135)) } catch { return }
            guard let self, fingers.count == 1, !lifting, !moved else { return }
            guard cursor else { state = .failed; return } // let a single resting finger reach PencilKit
            held = true
            emit(.dragBegin)
            while held {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                if held { emit(.hold) }
            }
        }
    }

    private func release(_ action: TrackpadAction) {
        held = false
        emit(action)
    }

    private func emit(_ action: TrackpadAction) { eventHandler?(action, position, gesture, 0, 0) }

    private func centroid() -> CGPoint {
        let sum = fingers.map { $0.location(in: view) }.reduce(CGPoint.zero) {
            CGPoint(x: $0.x + $1.x, y: $0.y + $1.y)
        }
        return CGPoint(x: sum.x / CGFloat(fingers.count), y: sum.y / CGFloat(fingers.count))
    }
}
