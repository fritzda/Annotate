import Foundation

/// Prove the candidate on a second TLS connection while the active display link continues
/// to carry video and ink. The candidate also has to supply its own fresh resume ticket.
@MainActor
final class LivePadRouteCandidate {
    typealias Dial = (ProbeInvitation, @escaping (LiveLink) -> Void, @escaping (String) -> Void) -> ChallengePeer
    private let dial: Dial
    private var generation: UUID?
    private var challenge: ChallengePeer?
    private var candidate: LiveLink?
    private var timeout: Task<Void, Never>?

    init(dial: @escaping Dial = { LiveLink.connect(invitation: $0, onReady: $1, onError: $2) }) {
        self.dial = dial
    }

    func start(_ offer: ProbeInvitation, using active: LivePadResume,
               ready: @escaping (LiveLink, LivePadResume) -> Void,
               failed: @escaping () -> Void) throws {
        var authorization = active
        guard authorization.redirect(to: offer) else { throw ProbeFailure("The route does not belong to this sharing session.") }
        cancel()
        let id = UUID()
        generation = id
        let reject = { [weak self] in
            guard let self, generation == id else { return }
            cancel()
            failed()
        }
        timeout = Task {
            do { try await Task.sleep(for: .seconds(40)) } catch { return }
            reject()
        }
        let attempt = dial(offer, { [weak self] peer in
            guard let self, generation == id else { peer.stop(); return }
            challenge = nil
            candidate = peer
            authorization.authenticated(using: offer)
            peer.onClose = { _ in reject() }
            peer.onResumeInvitation = { [weak self, weak peer] ticket in
                guard let self, let peer, generation == id else { return }
                guard authorization.accept(ticket) else { reject(); return }
                peer.onClose = nil
                peer.onResumeInvitation = nil
                candidate = nil
                generation = nil
                timeout?.cancel()
                timeout = nil
                ready(peer, authorization)
            }
            peer.startReading()
        }, { _ in reject() })
        if generation == id, candidate == nil { challenge = attempt }
    }

    func cancel() {
        generation = nil
        timeout?.cancel()
        timeout = nil
        challenge?.cancel()
        challenge = nil
        candidate?.onClose = nil
        candidate?.onResumeInvitation = nil
        candidate?.stop()
        candidate = nil
    }
}
