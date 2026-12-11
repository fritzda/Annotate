import CryptoKit
import Foundation
import Network
import Security

struct ProbeFailure: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}

enum PinCheck: String {
    case accepted, mismatchedPin, invalidCertificate
}

struct ExporterBinding {
    let bytes: Data
    let explicitContextWorked: Bool
}

enum FixtureTLS {
    static let liveServiceType = "_annotatelive._tcp"
    private static func options() -> NWProtocolTLS.Options {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv13)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv13)
        sec_protocol_options_set_tls_tickets_enabled(options, false)
        sec_protocol_options_set_tls_resumption_enabled(options, false)
        return tls
    }

    private static func parameters(_ tls: NWProtocolTLS.Options, interface: NWInterface.InterfaceType?,
                                   peerToPeer: Bool = false) -> NWParameters {
        let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        if let interface { parameters.requiredInterfaceType = interface }
        parameters.includePeerToPeer = peerToPeer
        return parameters
    }

    private static func serverParameters(identity: sec_identity_t, interface: NWInterface.InterfaceType?,
                                         peerToPeer: Bool = false) -> NWParameters {
        let tls = options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, identity)
        let parameters = parameters(tls, interface: interface, peerToPeer: peerToPeer)
        parameters.acceptLocalOnly = true
        return parameters
    }

    static func listener(identity: sec_identity_t, address: IPv4Address = .loopback,
                         interface: NWInterface.InterfaceType = .loopback) throws -> NWListener {
        let parameters = serverParameters(identity: identity, interface: interface)
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(address), port: .any)
        return try NWListener(using: parameters)
    }

    static func peerToPeerListener(identity: sec_identity_t, instance: UUID,
                                   interface: NWInterface.InterfaceType? = nil) throws -> NWListener {
        let parameters = serverParameters(identity: identity, interface: interface, peerToPeer: true)
        let listener = try NWListener(using: parameters)
        var service = NWListener.Service(name: instance.uuidString.lowercased(), type: liveServiceType, domain: "local.")
        service.noAutoRename = true
        listener.service = service
        return listener
    }

    static func client(
        port: NWEndpoint.Port,
        pin: Data,
        address: IPv4Address = .loopback,
        interface: NWInterface.InterfaceType = .loopback,
        verifying: @escaping @Sendable () -> Void = {},
        checked: @escaping @Sendable (PinCheck) -> Void
    ) -> NWConnection {
        client(to: .hostPort(host: .ipv4(address), port: port), pin: pin, interface: interface,
               peerToPeer: false, verifying: verifying, checked: checked)
    }

    static func client(to endpoint: NWEndpoint, pin: Data, interface: NWInterface.InterfaceType?, peerToPeer: Bool,
                       verifying: @escaping @Sendable () -> Void,
                       checked: @escaping @Sendable (PinCheck) -> Void) -> NWConnection {
        let tls = options()
        sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, "localhost")
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, peer, complete in
            verifying()
            let result = verify(sec_trust_copy_ref(peer).takeRetainedValue(), pin: pin)
            checked(result)
            complete(result == .accepted)
        }, .main)
        return NWConnection(to: endpoint, using: parameters(tls, interface: interface, peerToPeer: peerToPeer))
    }

    private static func verify(_ trust: SecTrust, pin: Data) -> PinCheck {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else { return .invalidCertificate }
        guard Data(SHA256.hash(data: SecCertificateCopyData(leaf) as Data)) == pin
        else { return .mismatchedPin }

        // Change only this handshake's trust evaluation. The pin was generated out of band.
        let policy = SecPolicyCreateSSL(true, "localhost" as CFString)
        guard SecTrustSetPolicies(trust, policy) == errSecSuccess,
              SecTrustSetAnchorCertificates(trust, [leaf] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess,
              SecTrustEvaluateWithError(trust, nil) else { return .invalidCertificate }
        return .accepted
    }

    static func binding(_ connection: NWConnection) throws -> ExporterBinding {
        guard let tls = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata
        else { throw ProbeFailure("missing TLS metadata") }
        let metadata = tls.securityProtocolMetadata
        guard sec_protocol_metadata_get_negotiated_tls_protocol_version(metadata) == .TLSv13,
              !sec_protocol_metadata_get_early_data_accepted(metadata) else {
            throw ProbeFailure("unexpected TLS version or early-data acceptance")
        }

        let label = "EXPORTER-Channel-Binding"
        // RFC 8446 §7.5 defines omitted and zero-length context as equivalent for TLS 1.3.
        let secret = label.withCString {
            sec_protocol_metadata_create_secret(metadata, label.utf8.count, $0, 32)
        }
        guard let secret else { throw ProbeFailure("TLS exporter unavailable") }
        let bytes = Data(secret as DispatchData)
        guard bytes.count == 32 else { throw ProbeFailure("unexpected exporter length") }

        // Also test the six-argument API with the exact RFC parameters. Its pointer is non-null.
        var unusedContextByte: UInt8 = 0
        let explicit = label.withCString {
            sec_protocol_metadata_create_secret_with_context(
                metadata, label.utf8.count, $0, 0, &unusedContextByte, 32
            )
        }
        if let explicit, Data(explicit as DispatchData) != bytes {
            throw ProbeFailure("explicit and omitted empty TLS 1.3 contexts disagree")
        }
        return ExporterBinding(bytes: bytes, explicitContextWorked: explicit != nil)
    }
}
