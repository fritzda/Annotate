import AppKit
import ApplicationServices

/// Retains the WindowServer identity of the audience window validated on the Mac.
struct SlideWindowBinding {
    let pid: pid_t
    let number: CGWindowID
    let display: CGRect
    let nativeTitle: String?
    let matchesServerTitle: Bool

    @MainActor func read(_ window: AXUIElement) -> SlideWindowObservation {
        // Read only the selected window. Both providers may be in different animation frames.
        let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow, number) as? [[String: Any]]
        let attributes = [kAXPositionAttribute, kAXSizeAttribute, kAXTitleAttribute] as CFArray
        var values: CFArray?
        if AXUIElementCopyMultipleAttributeValues(window, attributes, [], &values) == .success,
           let items = values as? [AnyObject], items.count == 3,
           CFGetTypeID(items[0]) == AXValueGetTypeID(), CFGetTypeID(items[1]) == AXValueGetTypeID() {
            var origin = CGPoint.zero, size = CGSize.zero
            if AXValueGetValue(items[0] as! AXValue, .cgPoint, &origin),
               AXValueGetValue(items[1] as! AXValue, .cgSize, &size) {
                return observation(axFrame: CGRect(origin: origin, size: size), axTitle: items[2] as? String, rows: rows)
            }
        }
        // Some accessibility providers implement only individual attribute reads.
        return observation(axFrame: LiveAX.axFrame(window), axTitle: LiveAX.attribute(window, kAXTitleAttribute) as? String, rows: rows)
    }

    func observation(axFrame: CGRect?, axTitle: String?, rows: [[String: Any]]?) -> SlideWindowObservation {
        guard let rows else { return .settling }
        let original = rows.filter { $0[kCGWindowNumber as String] as? CGWindowID == number }
        guard let row = original.first else { return .missing }
        guard original.count == 1, let owner = row[kCGWindowOwnerPID as String] as? pid_t else { return .settling }
        guard owner == pid else { return .otherOwner }
        guard let raw = row[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: raw as CFDictionary), !frame.isEmpty else { return .settling }
        let visible = row[kCGWindowIsOnscreen as String] as? Bool == true
        let display = display.insetBy(dx: -1, dy: -1)
        guard display.contains(frame) else { return visible ? .moved(frame) : .otherSpace }
        guard let axFrame, !axFrame.isEmpty, display.contains(axFrame), Self.sameFrame(frame, axFrame) else { return .settling }
        if let nativeTitle {
            let serverTitle = row[kCGWindowName as String] as? String
            if matchesServerTitle, let serverTitle, !serverTitle.isEmpty, serverTitle != axTitle { return .settling }
            if (axTitle ?? "") != nativeTitle {
                guard let axTitle, !axTitle.isEmpty else { return .settling }
                return visible ? .changedTitle(axTitle) : .otherSpace
            }
        }
        return .onDisplay(frame, visible: visible)
    }

    static func sameFrame(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        abs(lhs.minX - rhs.minX) <= 1 && abs(lhs.minY - rhs.minY) <= 1 &&
            abs(lhs.width - rhs.width) <= 1 && abs(lhs.height - rhs.height) <= 1
    }
}

enum SlideWindowObservation: Equatable {
    case onDisplay(CGRect, visible: Bool)
    case settling, otherSpace, missing, otherOwner, moved(CGRect), changedTitle(String)

    var visibleFrame: CGRect? {
        if case .onDisplay(let frame, true) = self { return frame }
        return nil
    }

    var onApprovedDisplay: Bool {
        if case .onDisplay = self { return true }
        return false
    }

    fileprivate var terminalDetail: String? {
        switch self {
        case .missing: "The original audience window closed. If the editor is open, start Slide Show again, then choose the playing window."
        case .moved: "The original audience window moved off the shared display. Return it to that display and choose it again."
        case .otherOwner, .changedTitle: "The selected audience window was replaced. Choose the currently playing slideshow."
        default: nil
        }
    }

    fileprivate func agrees(with other: Self) -> Bool {
        switch (self, other) {
        case let (.onDisplay(lhs, leftVisible), .onDisplay(rhs, rightVisible)):
            leftVisible == rightVisible && SlideWindowBinding.sameFrame(lhs, rhs)
        case let (.moved(lhs), .moved(rhs)): SlideWindowBinding.sameFrame(lhs, rhs)
        default: self == other
        }
    }
}

/// Drop the wire grant on the first inconsistent sample. Only repeated observations of the
/// retained window can establish a return or confirm that the original show is gone.
struct SlideWindowStability {
    private var confirmedFrame: CGRect?
    private var previous: (value: SlideWindowObservation, since: ContinuousClock.Instant, last: ContinuousClock.Instant, count: Int)?

    mutating func check(_ value: SlideWindowObservation, resuming: Bool, now: ContinuousClock.Instant = .now) -> SlideAvailability {
        if let frame = value.visibleFrame, !resuming,
           confirmedFrame.map({ SlideWindowBinding.sameFrame($0, frame) }) ?? true, previous == nil {
            confirmedFrame = frame
            return .ready
        }
        var sample = (value: value, since: now, last: now, count: 1)
        if let prior = previous, prior.value.agrees(with: value), prior.last.duration(to: now) <= .milliseconds(1500) {
            sample = (prior.value, prior.since, now, prior.count + 1)
        }
        previous = sample
        let elapsed = sample.since.duration(to: now)
        if let frame = value.visibleFrame, sample.count >= 2, elapsed >= .milliseconds(250) {
            confirmedFrame = frame
            // Keep the good samples during a paused native playback check. The first active
            // sample can clear them once the wire grant has actually been restored.
            if !resuming { previous = nil }
            return .ready
        }
        if let detail = value.terminalDetail, sample.count >= 3, elapsed >= .milliseconds(2400) {
            return .ended(SlideApprovalFailure(.windowMoved, detail))
        }
        switch value {
        case .onDisplay(_, false), .otherSpace: return .paused("Return to the Space containing the approved audience window.")
        default: return .paused("Waiting for macOS to confirm the approved audience window on the shared display.")
        }
    }
}
