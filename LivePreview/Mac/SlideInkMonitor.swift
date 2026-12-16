import Foundation

/// One monitor belongs to one approved audience window and wire grant.
@MainActor
final class SlideInkMonitor {
    private let window: any SlideControllingWindow
    private let isCurrent: () -> Bool
    private let deliver: (SlideStep) -> SlideAccess
    private let clear: () -> Void
    private let questionChanged: () -> Void
    private var position: String?
    private var pendingSteps: [SlideStep] = []
    private var readTask: Task<Void, Never>?
    private var nextPoll = ContinuousClock.now
    private(set) var question: UInt64?

    init(window: any SlideControllingWindow, position: String?, isCurrent: @escaping () -> Bool,
         deliver: @escaping (SlideStep) -> SlideAccess, clear: @escaping () -> Void,
         questionChanged: @escaping () -> Void) {
        self.window = window
        self.position = position
        self.isCurrent = isCurrent
        self.deliver = deliver
        self.clear = clear
        self.questionChanged = questionChanged
    }

    func stop() {
        readTask?.cancel()
        readTask = nil
        pendingSteps.removeAll()
        question = nil
    }

    func poll() {
        if readTask == nil, ContinuousClock.now >= nextPoll { read(after: nil) }
    }

    func step(_ step: SlideStep) {
        guard isCurrent() else { return }
        if readTask != nil, position != nil {
            // Sample each delivered step before the next one can navigate back to the same slide.
            // The wire already limits input to eight steps per second.
            if pendingSteps.count < 8 { pendingSteps.append(step) }
            return
        }
        if position == nil {
            // An unobservable player can still advance. Only the newest step can ask for a manual clear.
            readTask?.cancel()
            readTask = nil
        }
        setQuestion(nil)
        if deliver(step) == .ready { read(after: step.sequence) }
        else { drain() }
    }

    func resolve(_ choice: SlideInkChoice) {
        guard question == choice.sequence, isCurrent(), window.focused else { return }
        // A later position sample must not undo the user's Keep decision or clear fresh ink twice.
        readTask?.cancel()
        readTask = nil
        position = nil
        setQuestion(nil)
        if choice.clear { clear() }
        drain()
    }

    private func read(after sequence: UInt64?) {
        guard isCurrent() else { return }
        let previous = position
        readTask = Task { [weak self, window] in
            let first = await window.slidePosition()
            guard let self, !Task.isCancelled else { return }
            guard isCurrent() else { stop(); return }
            var observed = first
            // Some players return from Next while the audience view is still changing pages.
            if sequence != nil, let previous, first == previous {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                guard isCurrent() else { stop(); return }
                observed = await window.slidePosition()
            }
            guard !Task.isCancelled else { return }
            readTask = nil
            guard isCurrent(), window.focused else { pendingSteps.removeAll(); return }
            nextPoll = observed == nil ? .now.advanced(by: .seconds(2)) : .now
            if let observed { position = observed }
            if let previous, let observed, previous != observed {
                setQuestion(nil)
                clear()
            } else if let sequence, observed == nil || previous == nil {
                setQuestion(sequence)
            }
            drain()
        }
    }

    private func drain() {
        guard readTask == nil, !pendingSteps.isEmpty else { return }
        step(pendingSteps.removeFirst())
    }

    private func setQuestion(_ value: UInt64?) {
        guard question != value else { return }
        question = value
        questionChanged()
    }
}
