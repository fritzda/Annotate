import Foundation
import Network

/// In-memory authorization for one display share. Each authenticated connection rotates its ticket.
struct LivePadResume {
    private var destination: ProbeInvitation.Destination
    private var port: NWEndpoint.Port
    private let pin: Data
    private var lastToken: Data
    private(set) var ticket: ProbeInvitation?
    private(set) var deadline: ContinuousClock.Instant?

    init(_ initial: ProbeInvitation) {
        destination = initial.destination
        port = initial.port
        pin = initial.pin
        lastToken = initial.token
    }

    mutating func accept(_ next: ProbeInvitation) -> Bool {
        guard ticket == nil, next.destination == destination, next.port == port, next.pin == pin,
              next.token != lastToken else { return false }
        ticket = next
        return true
    }

    mutating func authenticated(using invitation: ProbeInvitation) {
        lastToken = invitation.token
        ticket = nil
    }

    /// Only the currently authenticated Mac may offer a replacement route to the same pinned key.
    mutating func redirect(to next: ProbeInvitation) -> Bool {
        guard next.pin == pin, next.token != lastToken, next.token != ticket?.token else { return false }
        destination = next.destination
        port = next.port
        ticket = next
        return true
    }

    mutating func pause(at now: ContinuousClock.Instant = .now) -> ContinuousClock.Instant {
        if let deadline { return deadline }
        let end = now.advanced(by: .seconds(60))
        deadline = end
        return end
    }

    func hasExpired(at now: ContinuousClock.Instant = .now) -> Bool {
        deadline.map { $0 <= now } ?? false
    }

    mutating func returned() { deadline = nil }
}
