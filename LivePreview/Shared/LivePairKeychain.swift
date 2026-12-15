import CryptoKit
import Foundation
import Security

protocol LivePairStoring {
    func read() throws -> LivePairRecord?
    func add(_ peer: LivePairRecord) throws
    func forget() throws
}

struct LivePairKeychain: LivePairStoring {
    let account: String
    init(account: String = "remembered-peer") { self.account = account }

    private var query: [CFString: Any] {
        var fields: [CFString: Any] = [kSecClass: kSecClassGenericPassword,
            kSecAttrService: "Annotate.Live.Pairing.v1", kSecAttrAccount: account, kSecAttrSynchronizable: false]
#if os(iOS)
        fields[kSecUseDataProtectionKeychain] = true
#endif
        return fields
    }

    func read() throws -> LivePairRecord? {
        var request = query
        request[kSecReturnData] = true
        request[kSecMatchLimit] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let bytes = value as? Data else { throw LivePairWire.invalid }
#if os(macOS)
        let clear = try JSONDecoder().decode(MacDeviceEnvelope.self, from: bytes).open()
#else
        let clear = bytes
#endif
        let record = try JSONDecoder().decode(LivePairRecord.self, from: clear)
        guard record.secret.count == 32 else { throw LivePairWire.invalid }
        return record
    }

    /// An existing peer is only replaced after an explicit Forget.
    func add(_ peer: LivePairRecord) throws {
        guard peer.secret.count == 32 else { throw LivePairWire.invalid }
        var fields = query
        let clear = try JSONEncoder().encode(peer)
#if os(macOS)
        fields[kSecValueData] = try JSONEncoder().encode(MacDeviceEnvelope(sealing: clear))
#else
        fields[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        fields[kSecValueData] = clear
#endif
        fields[kSecAttrLabel] = "Annotate Live paired device"
        try check(SecItemAdd(fields as CFDictionary, nil))
    }

    func forget() throws {
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            throw ProbeFailure("The device Keychain is unavailable (\(status)). Unlock the device and try again.")
        }
    }
}

#if os(macOS)
/// The standalone Mac host also supports signing without a provisioning profile. Its login
/// Keychain holds only ciphertext and a Secure Enclave wrapped key, usable on this Mac when unlocked.
private struct MacDeviceEnvelope: Codable {
    let deviceKey: Data
    let publicKey: Data
    let sealed: Data

    init(sealing bytes: Data) throws {
        guard SecureEnclave.isAvailable, let access = SecAccessControlCreateWithFlags(nil,
            kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage], nil) else {
            throw ProbeFailure("Remembering an iPad requires a Mac with an available Secure Enclave.")
        }
        let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
        let other = P256.KeyAgreement.PrivateKey().publicKey
        deviceKey = key.dataRepresentation
        publicKey = other.x963Representation
        sealed = try ChaChaPoly.seal(bytes, using: Self.wrapping(key, other)).combined
    }

    func open() throws -> Data {
        let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: deviceKey)
        let other = try P256.KeyAgreement.PublicKey(x963Representation: publicKey)
        return try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: sealed), using: Self.wrapping(key, other))
    }

    private static func wrapping(_ key: SecureEnclave.P256.KeyAgreement.PrivateKey,
                                 _ other: P256.KeyAgreement.PublicKey) throws -> SymmetricKey {
        try key.sharedSecretFromKeyAgreement(with: other).hkdfDerivedSymmetricKey(using: SHA256.self,
            salt: other.x963Representation, sharedInfo: Data("Annotate Mac Keychain v1".utf8), outputByteCount: 32)
    }
}
#endif
