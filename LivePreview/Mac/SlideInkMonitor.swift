import Foundation

/// One monitor belongs to one approved audience window and wire grant.
@MainActor
final class SlideInkMonitor {
    private struct Question {
        let sequence: UInt64
        let supportsInkFence: Bool
        var observedPosition: String?
    }

    private let window: any SlideControllingWindow
    private let isCurrent: () -> Bool
    private let reportStep: (SlideAccess) -> Void
    private let settled: (SlideStep) -> Void
    private let clear: () -> Void
    private let questionChanged: () -> Void
    private var position: String?
    private var pendingSteps: [SlideStep] = []
    private var readTask: Task<Void, Never>?
    private var readingStep: SlideStep?
    private var nextPoll = ContinuousClock.now
    private var pendingQuestion: Question?
    var question: UInt64? { pendingQuestion?.sequence }
    var offersChoiceFence: Bool { pendingQuestion?.supportsInkFence == true }

    init(window: any SlideControllingWindow, position: String?, isCurrent: @escaping () -> Bool,
         reportStep: @escaping (SlideAccess) -> Void, settled: @escaping (SlideStep) -> Void, clear: @escaping () -> Void,
         questionChanged: @escaping () -> Void) {
        self.window = window
        self.position = position
        self.isCurrent = isCurrent
        self.reportStep = reportStep
        self.settled = settled
        self.clear = clear
        self.questionChanged = questionChanged
    }

    func stop() {
        cancelRead()
        let waiting = pendingSteps
        pendingSteps.removeAll()
        pendingQuestion = nil
        waiting.forEach(settled)
    }

    private func cancelRead() {
        readTask?.cancel()
        readTask = nil
        if let readingStep {
            self.readingStep = nil
            settled(readingStep)
        }
    }

    func poll() {
        if readTask == nil, ContinuousClock.now >= nextPoll { read(after: nil) }
    }

    func step(_ step: SlideStep) {
        guard isCurrent() else { settled(step); return }
        if readTask != nil, position != nil {
            // Sample each delivered step before the next one can navigate back to the same slide.
            // The wire already limits input to eight steps per second.
            if pendingSteps.count < 8 { pendingSteps.append(step) } else { settled(step) }
            return
        }
        let outcome = window.step(step.direction)
        // The presentation application may return after macOS has switched windows or the grant was withdrawn.
        guard isCurrent() else { settled(step); return }
        if outcome == .ready {
            // A delivered step supersedes the last question and any outstanding unobservable read.
            // A boundary or hidden control leaves the previous step's decision intact.
            cancelRead()
            pendingQuestion = nil
        }
        reportStep(outcome)
        if outcome == .ready { read(after: step) }
        else { settled(step); drain() }
    }

    func resolve(_ choice: SlideInkChoice) {
        guard let pendingQuestion, pendingQuestion.sequence == choice.sequence, isCurrent(), window.focused else { return }
        // Keep the last confirmed destination. A position from before the unanswered step is stale.
        cancelRead()
        position = pendingQuestion.observedPosition
        dismissQuestion()
        if choice.clear { clear() }
        if position == nil {
            nextPoll = .now
            poll()
        }
        drain()
    }

    private func read(after step: SlideStep?) {
        guard isCurrent() else {
            if let step { settled(step) }
            return
        }
        let previous = position
        readingStep = step
        readTask = Task { [weak self, window] in
            guard !Task.isCancelled else { return }
            var observed = await window.slidePosition()
            guard let self, !Task.isCancelled else { return }
            guard isCurrent() else { stop(); return }
            // Keep the next arrow queued through a short settling period. Native and AX players
            // can return the previous slide more than once after their audience view has moved.
            for delay in [100, 200, 350] {
                guard step != nil, let previous, observed == previous else { break }
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard isCurrent(), window.focused else { stop(); return }
                observed = await window.slidePosition()
                guard !Task.isCancelled else { return }
            }
            guard isCurrent(), window.focused else { stop(); return }
            readTask = nil
            readingStep = nil
            nextPoll = observed == nil ? .now.advanced(by: .seconds(2)) : .now
            if let observed { position = observed }
            if let previous, let observed, previous != observed {
                dismissQuestion()
                clear()
            } else if let step, observed == nil || previous == nil {
                pendingQuestion = Question(sequence: step.sequence, supportsInkFence: step.inkFence == true, observedPosition: observed)
                questionChanged()
            } else if let observed {
                pendingQuestion?.observedPosition = observed
            }
            // The ordered reset, when present, must reach the iPad before its pen is released.
            if let step { settled(step) }
            drain()
        }
    }

    private func drain() {
        guard readTask == nil, !pendingSteps.isEmpty else { return }
        step(pendingSteps.removeFirst())
    }

    private func dismissQuestion() {
        guard pendingQuestion != nil else { return }
        pendingQuestion = nil
        questionChanged()
    }
}
