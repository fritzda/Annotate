import Darwin
import SwiftUI

@main
struct TLSProbeApp: App {
    var body: some Scene { WindowGroup { ProbeView() } }
}

private struct ProbeView: View {
    @State private var invitation = ""
    @State private var status = ""
    @State private var peer: ChallengePeer?
    @MainActor private static var importedAttempted = false
    @State private var runID = UUID()

    var body: some View {
        Form {
            Section("Mac invitation") {
                SecureField("Paste one-time invitation", text: $invitation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Test TLS connection", action: manual).disabled(peer != nil || invitation.isEmpty)
            }
            if !status.isEmpty { Text(status).accessibilityIdentifier("tlsProbeResult") }
        }
        .onAppear {
            if ProcessInfo.processInfo.arguments.contains("-M0UseImportedInvitation"), !Self.importedAttempted {
                Self.importedAttempted = true
                imported()
            }
        }
        .onDisappear { peer?.cancel() }
    }

    private func manual() {
        do {
            let entry = try ProbeInvitation.parse(invitation)
            invitation = ""
            run(entry, saveResult: false)
        } catch { status = String(describing: error) }
    }

    private var documents: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    private func imported() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("m0-invitation.txt")
        let args = ProcessInfo.processInfo.arguments
        let flag = args.firstIndex(of: "-M0RunID")
        let supplied = flag.flatMap { $0 + 1 < args.count ? UUID(uuidString: args[$0 + 1]) : nil }
        if let supplied { runID = supplied }
        var unlinked = false
        do {
            let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw ProbeFailure("Cannot open invitation.") }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? file.close() }
            guard unlink(url.path) == 0 else { throw ProbeFailure("Cannot consume invitation.") }
            unlinked = true
            guard flag == nil || supplied != nil else { throw ProbeFailure("Invalid public run identifier.") }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, (1..<200).contains(info.st_size) else {
                throw ProbeFailure("Invalid invitation file.")
            }
            let bytes = try file.read(upToCount: 200) ?? Data()
            guard let text = String(data: bytes, encoding: .utf8) else { throw ProbeFailure("Invalid invitation.") }
            let entry = try ProbeInvitation.parse(text)
            try save("connecting")
            run(entry, saveResult: true)
        } catch {
            status = "FAIL · Could not import the private invitation."
            if unlinked || unlink(url.path) == 0 || errno == ENOENT { try? save("import-failed") }
        }
    }

    private func run(_ entry: ProbeInvitation, saveResult: Bool) {
        status = "Checking the Mac over Wi-Fi…"
        let client = ChallengePeer.tablet(entry, interface: .wifi) { outcome in
            let result: String
            switch outcome {
            case .success:
                status = "PASS · Pinned TLS 1.3 · Both peers confirmed the 32-byte exporter."
                result = "pass"
            case .failure(let error):
                let stage = peer?.diagnostics.stage.rawValue ?? "beforeTLS"
                let reason = peer?.diagnostics.failure?.rawValue ?? "unknown"
                status = "FAIL · \(error) · \(stage) / \(reason)"
                result = "fail"
            }
            if saveResult {
                do { try save(result) } catch { status = "FAIL · Could not write the local result." }
            }
            peer = nil
        }
        peer = client
        if saveResult {
            client.onObservation = { _ in try? save("connecting") }
        }
        client.start()
    }

    private func save(_ result: String) throws {
        struct Evidence: Encodable {
            let runID: UUID
            let status: String
            let exactPinVerified: Bool
            let negotiatedTLS: String
            let exporter32Bytes: Bool
            let mutualExporterConfirmed: Bool
            let diagnostic: ChallengeDiagnostics?
        }
        let verified = peer?.tls13ExporterVerified == true
        let evidence = Evidence(runID: runID, status: result, exactPinVerified: peer?.pinnedLeafVerified == true,
                                negotiatedTLS: verified ? "TLS 1.3" : "unconfirmed",
                                exporter32Bytes: verified, mutualExporterConfirmed: result == "pass",
                                diagnostic: peer?.diagnostics)
        let json = try JSONEncoder().encode(evidence)
        try json.write(to: documents.appendingPathComponent("m0-tls-result.json"), options: [.atomic, .completeFileProtection])
    }
}
