import AppKit
import Foundation

@main
enum TrackpadChecks {
    @MainActor static func main() throws {
        let bounds = CGRect(x: -1920, y: -360, width: 1920, height: 1080)
        precondition(TrackpadInput.point(0, 0, in: bounds) == CGPoint(x: -1920, y: -360))
        precondition(TrackpadInput.point(1, 1, in: bounds) == CGPoint(x: -1, y: 719))
        precondition(TrackpadInput.point(0.5, 0.5, in: bounds) == CGPoint(x: -960, y: 180))
        precondition(TrackpadInput.point(.nan, 0, in: bounds) == nil)
        precondition(TrackpadInput.point(0, 1.1, in: bounds) == nil)

        let epoch = UUID(), grant = UUID(), drag = UUID()
        func input(_ action: TrackpadAction, _ seq: UInt64, id: UUID = drag,
                   arm: UUID = grant, dx: Double = 0) -> TrackpadInput {
            TrackpadInput(grant: arm, gesture: id, sequence: seq, action: action, u: 0.2, v: 0.8, dx: dx)
        }
        let packet = input(.dragBegin, 1)
        let bytes = try JSONEncoder().encode(packet)
        precondition(TrackpadInput.read(bytes) == packet)
        precondition(TrackpadInput.read(Data(repeating: 32, count: 513)) == nil)
        let excessive = try JSONEncoder().encode(input(.scroll, 1, dx: 241))
        let spurious = try JSONEncoder().encode(input(.click, 1, dx: 10))
        precondition(TrackpadInput.read(excessive) == nil && TrackpadInput.read(spurious) == nil)
        var session = TrackpadSession()
        precondition(!session.accept(packet, epoch: epoch, now: 0))
        session.arm(grant, epoch: epoch)
        precondition(!session.accept(input(.click, 1, arm: UUID()), epoch: epoch, now: 0))
        precondition(!session.accept(packet, epoch: UUID(), now: 0))
        precondition(!session.accept(input(.dragMove, 1), epoch: epoch, now: 0))
        precondition(session.accept(input(.dragBegin, 2), epoch: epoch, now: 0))
        precondition(!session.accept(input(.dragBegin, 2), epoch: epoch, now: 0.01))
        precondition(!session.accept(input(.dragMove, 3, id: UUID()), epoch: epoch, now: 0.1))
        precondition(session.accept(input(.hold, 4), epoch: epoch, now: 0.2))
        precondition(!session.dragExpired(at: 0.699))
        precondition(session.dragExpired(at: 0.700))
        precondition(session.disarm() && !session.disarm())
        precondition(!session.accept(input(.dragEnd, 5), epoch: epoch, now: 0.71))
        session.arm(grant, epoch: epoch)
        precondition(session.accept(input(.dragBegin, 1), epoch: epoch, now: 1))
        precondition(session.accept(input(.cancel, 2), epoch: epoch, now: 1.1))
        precondition(!session.disarm())

        let left = CGPoint(x: 40, y: 50), right = CGPoint(x: 80, y: 50)
        var pair = TrackpadPair(left, right)
        precondition(pair.update(CGPoint(x: 41, y: 51), CGPoint(x: 81, y: 51), rotation: true) == nil)
        precondition(pair.update(CGPoint(x: 49, y: 64), CGPoint(x: 89, y: 64), rotation: true) == .scroll(9, 14))
        pair = TrackpadPair(left, right)
        precondition(pair.update(CGPoint(x: 30, y: 50), CGPoint(x: 90, y: 50), rotation: true) == .action(.zoomIn))
        precondition(pair.update(CGPoint(x: 30, y: 50), CGPoint(x: 90, y: 50), rotation: true) == nil)
        pair = TrackpadPair(left, right)
        precondition(pair.update(CGPoint(x: 60, y: 30), CGPoint(x: 60, y: 70), rotation: true) == .action(.rotateRight))
        pair = TrackpadPair(left, right)
        precondition(pair.update(CGPoint(x: 60, y: 30), CGPoint(x: 60, y: 70), rotation: false) == nil)
        var taps = TrackpadTaps()
        let p = CGPoint(x: 10, y: 20)
        precondition(taps.tap(1, p, at: 0, secondary: true, smart: true).isEmpty)
        precondition(taps.tap(1, p, at: 0.20, secondary: true, smart: true).map(\.action) == [.doubleClick])
        precondition(taps.finish(secondary: true) == nil)
        precondition(taps.tap(2, p, at: 1, secondary: true, smart: true).isEmpty)
        precondition(taps.tap(2, p, at: 1.15, secondary: true, smart: true).map(\.action) == [.smartZoom])
        precondition(taps.tap(2, p, at: 2, secondary: true, smart: false).map(\.action) == [.secondary])
        precondition(taps.tap(2, p, at: 3, secondary: false, smart: true).isEmpty && taps.finish(secondary: false) == nil)
        precondition(taps.tap(1, p, at: 4, secondary: true, smart: true).isEmpty)
        precondition(taps.tap(1, CGPoint(x: 102, y: 28), at: 4.15, secondary: true, smart: true).map(\.action) == [.click])
        precondition(taps.finish(secondary: true)?.point == CGPoint(x: 102, y: 28))
        let point = CGPoint(x: 200, y: 300)
        guard let event = TrackpadEvents.mouse(.leftMouseDown, at: point, in: CGRect(x: 100, y: 100, width: 400, height: 300), window: 42, count: 2) else { fatalError("No Quartz event") }
        precondition(event.type == .leftMouseDown && event.location == point && event.getIntegerValueField(.mouseEventClickState) == 2)
        precondition(event.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent) == 42)
        precondition(NSEvent(cgEvent: event)?.windowNumber == 42)
        precondition(TrackpadScroll.value(current: 0.5, min: 0, max: 1, delta: 25, viewport: 100, content: 200) == 0.25)
        precondition(TrackpadScroll.value(current: 0.95, min: 0, max: 1, delta: -25, viewport: 100, content: 200) == 1)
        precondition(TrackpadScroll.value(current: 30, min: 10, max: 110, delta: 10, viewport: 100, content: 0) == 27.5)
        precondition(TrackpadScroll.value(current: 0, min: 0, max: 0, delta: 25, viewport: 100, content: 200) == nil)
        precondition(TrackpadWindow.menuPath(.rotateRight, bundle: "com.apple.Safari") == nil)
        precondition(TrackpadWindow.menuPath(.rotateRight, bundle: "com.apple.Preview")?.item == "Rotate Right")
        precondition(TrackpadWindow.menuPath(.back, bundle: "com.apple.Safari")?.item == "Back")
        precondition(TrackpadWindow.menuPath(.zoomIn, bundle: "com.apple.Terminal") == nil)
        var displayPointer = TrackpadDisplayPointer()
        let double = displayPointer.events(.doubleClick, at: point)
        precondition(double.map(\.type) == [.leftMouseDown, .leftMouseUp, .leftMouseDown, .leftMouseUp])
        precondition(double.map { $0.getIntegerValueField(.mouseEventClickState) } == [1, 1, 2, 2])
        precondition(displayPointer.events(.secondary, at: point).map(\.type) == [.rightMouseDown, .rightMouseUp])
        precondition(displayPointer.events(.move, at: point).first?.location == point)
        let scroll = displayPointer.events(.scroll, at: point, dx: -8, dy: 12).first!
        precondition(scroll.type == .scrollWheel && scroll.location == point)
        precondition(scroll.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == 12 && scroll.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) == -8)
        // A slow two-finger swipe travels a point per four samples. Quartz takes whole pixel deltas.
        var slow = TrackpadPair(left, right)
        var deliveredPixels: Int64 = 0
        for step in 28...68 {
            let y = CGFloat(step) / 4
            if case let .scroll(dx, dy) = slow.update(CGPoint(x: left.x, y: left.y + y),
                                                       CGPoint(x: right.x, y: right.y + y), rotation: true) {
                let event = displayPointer.events(.scroll, at: point, dx: dx, dy: dy).first!
                deliveredPixels += event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
            }
        }
        precondition(deliveredPixels == 17, "Subpixel motion was rounded away during a slow scroll")
        var stationary = TrackpadPair(left, right)
        let leftHalf = CGPoint(x: left.x, y: left.y + 7.5), rightHalf = CGPoint(x: right.x, y: right.y + 7.5)
        precondition(stationary.update(leftHalf, rightHalf, rotation: true) == .scroll(0, 8))
        precondition(stationary.update(leftHalf, rightHalf, rotation: true) == nil, "Resting fingers emitted wheel motion")
        precondition(displayPointer.events(.dragBegin, at: point).first?.type == .leftMouseDown)
        let end = CGPoint(x: 40, y: 55)
        precondition(displayPointer.events(.dragMove, at: end).first?.type == .leftMouseDragged)
        let cancel = displayPointer.events(.cancel, at: .zero)
        precondition(cancel.count == 1 && cancel[0].type == .leftMouseUp && cancel[0].location == end)
        precondition(displayPointer.events(.cancel, at: .zero).isEmpty)
        precondition(TrackpadDisplay.allows(bundle: "com.example.Reader", own: "example.host"))
        precondition(!TrackpadDisplay.allows(bundle: "example.host", own: "example.host"))
        precondition(!TrackpadDisplay.allows(bundle: "com.apple.systempreferences", own: "example.host"))
        print("PASS Quartz display edges, input bounds, grants, ordering, drag identity, cancellation, 500 ms lease, scroll/pinch/rotation arbitration, single/double taps, window-addressed Quartz mouse records, scroll-bar values, app scopes, native display clicks, wheel deltas and one drag release")
    }
}
