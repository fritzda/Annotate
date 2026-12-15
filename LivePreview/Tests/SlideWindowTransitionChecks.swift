import AppKit

/// Use the same WindowServer and accessibility evidence classifier as the physical host.
struct SlideWindowTransitionChecks {
    let binding: SlideWindowBinding
    let frame: CGRect
    let row: [String: Any]
    let title: String

    func sample(_ axFrame: CGRect?) -> SlideWindowObservation {
        binding.observation(axFrame: axFrame, axTitle: title, rows: [row])
    }

    func run() {
        let start = ContinuousClock.now
        func ready(_ value: SlideAvailability) -> Bool { if case .ready = value { return true }; return false }
        func paused(_ value: SlideAvailability) -> Bool { if case .paused = value { return true }; return false }
        func ended(_ value: SlideAvailability) -> Bool {
            if case .ended(let failure) = value { return failure.status == .windowMoved }; return false
        }
        var state = SlideWindowStability()
        let good = sample(frame)
        precondition(ready(state.check(good, resuming: false, now: start)))
        let outside = frame.offsetBy(dx: 2100, dy: 0)
        var moved = row, hidden = row, renamed = row, newOwner = row, lookalike = row
        moved[kCGWindowBounds as String] = outside.dictionaryRepresentation
        hidden.removeValue(forKey: kCGWindowIsOnscreen as String)
        renamed[kCGWindowName as String] = "Another show"
        newOwner[kCGWindowOwnerPID as String] = Int32(999)
        lookalike[kCGWindowNumber as String] = UInt32(42)
        for transient in [
            sample(outside), sample(nil),
            binding.observation(axFrame: frame, axTitle: nil, rows: [row]),
            binding.observation(axFrame: frame, axTitle: "Editor", rows: [row]),
            binding.observation(axFrame: frame, axTitle: title, rows: [renamed]),
            binding.observation(axFrame: outside, axTitle: title, rows: [moved]),
            binding.observation(axFrame: frame, axTitle: title, rows: [hidden]),
            binding.observation(axFrame: frame, axTitle: title, rows: [lookalike]),
            binding.observation(axFrame: frame, axTitle: title, rows: nil)
        ] {
            state = SlideWindowStability()
            precondition(paused(state.check(transient, resuming: false, now: start)))
            precondition(paused(state.check(good, resuming: true, now: start + .milliseconds(50))))
            precondition(ready(state.check(good, resuming: true, now: start + .milliseconds(500))))
        }
        for invalid in [
            binding.observation(axFrame: outside, axTitle: title, rows: [moved, lookalike]),
            binding.observation(axFrame: frame, axTitle: "Another show", rows: [renamed]),
            binding.observation(axFrame: frame, axTitle: title, rows: [newOwner]),
            binding.observation(axFrame: frame, axTitle: title, rows: [lookalike])
        ] {
            state = SlideWindowStability()
            for tick in 0...3 {
                precondition(paused(state.check(invalid, resuming: true, now: start + .milliseconds(tick * 600))))
            }
            precondition(ended(state.check(invalid, resuming: true, now: start + .seconds(3))))
        }
        // A different Space or a temporarily contradictory accessibility title cannot prove closure.
        for unconfirmed in [
            binding.observation(axFrame: frame, axTitle: title, rows: [hidden]),
            binding.observation(axFrame: frame, axTitle: "Editor", rows: [row]),
            sample(outside)
        ] {
            state = SlideWindowStability()
            for tick in 0...8 {
                precondition(paused(state.check(unconfirmed, resuming: true, now: start + .milliseconds(tick * 600))))
            }
        }
    }
}
