import Foundation

@main
private enum PairPrivacyChecks {
    static func main() throws {
        let now = ContinuousClock.now
        var window = LiveEnrollmentWindow()
        precondition(!window.isOpen(at: now))
        window.open(at: now)
        precondition(window.isOpen(at: now) && window.isOpen(at: now.advanced(by: .seconds(89))))
        precondition(!window.isOpen(at: now.advanced(by: .seconds(90))))
        window.open(at: now)
        window.close()
        precondition(!window.isOpen(at: now))

        let chosen = LivePairRecord(name: "Saved name", secret: ProbeInvitation.randomBytes())
        let other = LivePairRecord(name: chosen.name, secret: ProbeInvitation.randomBytes())
        let grant = LiveSharePeer(chosen)!
        precondition(grant.isRemembered && grant.permits(chosen) && !grant.permits(other) && !grant.permits(nil))
        precondition(LiveSharePeer(LivePairRecord(name: chosen.name, secret: Data())) == nil)
        precondition(LiveSharePeer(nil, allowDevelopmentFiles: false) == nil)
#if ANNOTATE_DEVELOPMENT_INVITATIONS
        precondition(LiveSharePeer(nil, allowDevelopmentFiles: true)?.isRemembered == false)
#else
        precondition(LiveSharePeer(nil, allowDevelopmentFiles: true) == nil)
#endif

        let first = LivePairBeacon(instance: UUID(), request: false, record: chosen)
        let next = LivePairBeacon(instance: UUID(), request: false, record: chosen)
        precondition(first.tag != next.tag && first.txt.dictionary["name"] == LivePairBeacon.publicName)
        precondition(!first.txt.dictionary.values.contains(chosen.name))
        let unknown = LivePairBeacon(instance: UUID(), request: true, record: nil)
        precondition(unknown.tag.isEmpty && unknown.name == first.name)
        let greeting = LivePairGreeting(beacon: next, challenge: ProbeInvitation.randomBytes())
        let nonce = ProbeInvitation.randomBytes()
        precondition((try? LivePairSession.returning(other, greeting: greeting, nonce: nonce)) == nil)
        let session = try LivePairSession.returning(chosen, greeting: greeting, nonce: nonce)
        let request = Data("synthetic pairing fixture".utf8)
        let sealed = try session.seal(request, label: "iPad request")
        let received = try session.open(sealed, label: "iPad request")
        precondition(received == request)
        try checkPrivateCache()
        print("PASS explicit enrollment deadline, cancelled window, selected peer grant, revoked and mismatched identities, generic discovery, per-instance private tag")
    }

    private static func checkPrivateCache() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
        defer { try? files.removeItem(at: directory) }
        try LiveHostCache.prepare(directory)
        let directoryMode = try files.attributesOfItem(atPath: directory.path)[.posixPermissions] as? NSNumber
        precondition(directoryMode?.intValue == 0o700)
        let url = directory.appendingPathComponent("status.json")
        for count in [1, 2] {
            let bytes = Data("{\"frames\":\(count)}".utf8)
            try LiveHostCache.write(bytes, to: url)
            let mode = try files.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
            let saved = try Data(contentsOf: url)
            precondition(mode?.intValue == 0o600 && saved == bytes)
        }
        print("PASS private cache directory and atomic owner-only diagnostic replacements")
    }
}
