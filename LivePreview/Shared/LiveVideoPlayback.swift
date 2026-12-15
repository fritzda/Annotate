import Foundation

enum LiveVideoMode: String, Codable { case live, frozen }

/// A state announcement advertises support. Older peers ignore this optional control.
struct LiveVideoControl: Codable, Equatable {
    enum Kind: String, Codable { case request = "video.request.v1", state = "video.state.v1" }
    let kind: Kind
    let epoch: UUID
    let mode: LiveVideoMode

    static func read(_ bytes: Data, epoch: UUID?) -> Self? {
        guard let epoch, bytes.count <= 256, let value = try? JSONDecoder().decode(Self.self, from: bytes),
              value.epoch == epoch else { return nil }
        return value
    }
}

struct LiveVideoPlayback {
    enum Phase: String { case unavailable, live, freezing, frozen, resuming, waitingForFreshFrame }
    private(set) var phase: Phase = .unavailable

    var mayDecode: Bool { phase == .unavailable || phase == .live || phase == .waitingForFreshFrame }
    var cursorVideoStatus: String? {
        switch phase {
        case .freezing, .frozen: "Resume live video to control the Mac cursor"
        case .resuming, .waitingForFreshFrame: "Waiting for a fresh Mac picture to control the cursor"
        case .unavailable, .live: nil
        }
    }
    var wantsFrozen: Bool { phase == .freezing || phase == .frozen }

    /// Drop the previous epoch's picture but carry the user's freeze request into the new acknowledgement.
    mutating func fenceDisplay() { phase = wantsFrozen ? .freezing : .unavailable }

    var mayToggle: Bool { phase == .live || phase == .frozen }

    mutating func requestToggle() -> LiveVideoMode? {
        switch phase {
        case .live: phase = .freezing; return .frozen
        case .frozen: phase = .resuming; return .live
        default: return nil
        }
    }

    mutating func accept(_ mode: LiveVideoMode) {
        switch (phase, mode) {
        case (.unavailable, .live): phase = .live
        case (.unavailable, .frozen), (.freezing, .frozen): phase = .frozen
        case (.resuming, .live): phase = .waitingForFreshFrame
        default: break
        }
    }

    mutating func didPresent() {
        if phase == .waitingForFreshFrame { phase = .live }
    }
}
