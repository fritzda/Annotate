import Foundation

/// A fresh route invitation can be delivered over an already authenticated live link.
enum LiveRouteHandoff {
    private static let kind = "route.invitation"
    private struct Header: Decodable { let kind: String? }
    private struct Record: Codable { let kind: String; let invitation: String; var proposal: UUID? }
    struct Policy: Codable { let kind: String; let run: UUID; let automatic: Bool }

    static func policy(for run: UUID, automatic: Bool) throws -> Data {
        try JSONEncoder().encode(Policy(kind: "route.policy", run: run, automatic: automatic))
    }

    static func policy(in data: Data) -> Policy? {
        guard data.count <= 160, let mode = try? JSONDecoder().decode(Policy.self, from: data), mode.kind == "route.policy" else { return nil }
        return mode
    }

    private struct Decline: Codable { let kind: String; let proposal: UUID }

    static func declined(_ id: UUID) throws -> Data {
        try JSONEncoder().encode(Decline(kind: "route.declined", proposal: id))
    }

    static func declinedProposal(_ data: Data) -> UUID? {
        guard data.count <= 128, let answer = try? JSONDecoder().decode(Decline.self, from: data), answer.kind == "route.declined" else { return nil }
        return answer.proposal
    }

    static func encode(_ invitation: ProbeInvitation, proposal: UUID? = nil) throws -> Data {
        try JSONEncoder().encode(Record(kind: kind, invitation: invitation.text, proposal: proposal))
    }

    static func isProposal(_ data: Data) -> Bool {
        data.count <= 1024 * 1024 && (try? JSONDecoder().decode(Header.self, from: data).kind) == kind
    }

    static func decode(_ data: Data) throws -> ProbeInvitation? {
        try decodeProposal(data)?.invitation
    }

    static func decodeProposal(_ data: Data) throws -> (invitation: ProbeInvitation, id: UUID?)? {
        guard data.count <= 1024 * 1024 else { throw ProbeFailure("The control record is too large.") }
        let decoder = JSONDecoder()
        guard try decoder.decode(Header.self, from: data).kind == kind else { return nil }
        guard data.count <= 512 else { throw ProbeFailure("The route invitation is too large.") }
        let record = try decoder.decode(Record.self, from: data)
        return (try ProbeInvitation.parse(record.invitation), record.proposal)
    }
}
