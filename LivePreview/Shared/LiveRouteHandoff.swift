import Foundation

/// A fresh route invitation can be delivered over an already authenticated live link.
enum LiveRouteHandoff {
    private static let kind = "route.invitation"
    private struct Header: Decodable { let kind: String? }
    private struct Record: Codable { let kind: String; let invitation: String }

    static func encode(_ invitation: ProbeInvitation) throws -> Data {
        try JSONEncoder().encode(Record(kind: kind, invitation: invitation.text))
    }

    static func decode(_ data: Data) throws -> ProbeInvitation? {
        guard data.count <= 1024 * 1024 else { throw ProbeFailure("The control record is too large.") }
        let decoder = JSONDecoder()
        guard try decoder.decode(Header.self, from: data).kind == kind else { return nil }
        guard data.count <= 512 else { throw ProbeFailure("The route invitation is too large.") }
        return try ProbeInvitation.parse(decoder.decode(Record.self, from: data).invitation)
    }
}
