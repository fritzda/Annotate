import CryptoKit
import Foundation
import Security

// macOS fixture issuer. The temporary P-256 key reaches openssl through an anonymous pipe.
// No Keychain import or file-backed private key is needed.
struct FixtureIdentity {
    let identity: sec_identity_t
    let pin: Data
    let certificate: Data

    init(config: String) throws {
        let key = P256.Signing.PrivateKey()
        let issuer = Process()
        issuer.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        issuer.arguments = [
            "req", "-new", "-x509", "-batch", "-sha256", "-days", "1",
            "-config", config, "-key", "/dev/stdin", "-outform", "DER",
            "-set_serial", "0x" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        ]
        let input = Pipe(), output = Pipe()
        issuer.standardInput = input
        issuer.standardOutput = output
        try issuer.run()
        try input.fileHandleForWriting.write(contentsOf: Data(key.pemRepresentation.utf8))
        try input.fileHandleForWriting.close()
        let der = output.fileHandleForReading.readDataToEndOfFile()
        issuer.waitUntilExit()
        guard issuer.terminationStatus == 0,
              let leaf = SecCertificateCreateWithData(nil, der as CFData)
        else { throw ProbeFailure("could not issue the fixture certificate") }

        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate
        ]
        guard let privateKey = SecKeyCreateWithData(key.x963Representation as CFData, attributes as CFDictionary, nil),
              let keyAndCert = SecIdentityCreate(nil, leaf, privateKey),
              let tlsIdentity = sec_identity_create(keyAndCert)
        else { throw ProbeFailure("could not create the in-memory TLS identity") }
        identity = tlsIdentity
        pin = Data(SHA256.hash(data: der))
        certificate = der
    }
}
