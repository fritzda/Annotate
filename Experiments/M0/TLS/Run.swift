import Darwin
import CryptoKit
import Foundation
import Network

@MainActor
private final class Trials {
    private enum Peer { case client, server }

    private let fixture: FixtureIdentity
    private let referenceExecutable: URL
    private let listener: NWListener
    private var client: NWConnection?
    private var server: NWConnection?
    private var trial = 0
    private var pinCheck: PinCheck?
    private var clientBinding: ExporterBinding?
    private var serverBinding: ExporterBinding?
    private var firstBinding: Data?

    init(config: String, referenceExecutable: URL) throws {
        let fixture = try FixtureIdentity(config: config)
        self.fixture = fixture
        self.referenceExecutable = referenceExecutable
        listener = try FixtureTLS.listener(identity: fixture.identity)
    }

    func run() {
        deadline(for: 0)
        listener.stateUpdateHandler = { [self] state in
            MainActor.assumeIsolated {
                switch state {
                case .ready where trial == 0: next()
                case .failed(let error): fail("listener failed (\(error))")
                default: break
                }
            }
        }
        listener.newConnectionHandler = { [self] connection in
            MainActor.assumeIsolated {
                guard trial > 0, server == nil else { connection.cancel(); return }
                server = connection
                observe(connection, peer: .server)
            }
        }
        listener.start(queue: .main)
    }

    private func deadline(for number: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [self] in
            if trial == number { fail("five-second deadline reached in trial \(number)") }
        }
    }

    private func next() {
        guard let port = listener.port else { fail("listener has no bound port") }
        trial += 1
        client?.cancel()
        server?.cancel()
        server = nil
        clientBinding = nil
        serverBinding = nil
        pinCheck = nil
        deadline(for: trial)
        if trial == 4 {
            startReference(port: port)
            return
        }
        var pin = fixture.pin
        if trial == 3 { pin[0] ^= 1 }

        let number = trial
        let connection = FixtureTLS.client(port: port, pin: pin) { [self] verdict in
            MainActor.assumeIsolated {
                if trial == number { pinCheck = verdict }
            }
        }
        client = connection
        observe(connection, peer: .client)
    }

    private func startReference(port: NWEndpoint.Port) {
        let process = Process()
        process.executableURL = referenceExecutable
        process.arguments = [String(port.rawValue)]
        let input = Pipe()
        process.standardInput = input
        process.terminationHandler = { [self] process in
            DispatchQueue.main.async { [self] in
                guard process.terminationStatus == 0, serverBinding != nil else {
                    fail("independent peer exited with status \(process.terminationStatus)")
                }
                print("PASS Apple's TLS 1.3 exporter matched OpenSSL's explicit empty-context exporter on the same connection")
                server?.cancel()
                listener.cancel()
                exit(EXIT_SUCCESS)
            }
        }
        do {
            try process.run()
            try input.fileHandleForWriting.write(contentsOf: fixture.certificate)
            try input.fileHandleForWriting.close()
        } catch { fail("could not start the OpenSSL peer (\(error))") }
    }

    private func observe(_ connection: NWConnection, peer: Peer) {
        let number = trial
        connection.stateUpdateHandler = { [self, weak connection] state in
            MainActor.assumeIsolated {
                guard trial == number, let connection else { return }
                switch state {
                case .ready:
                    guard trial != 3 else { fail("a wrong-pin connection reached ready") }
                    do {
                        let binding = try FixtureTLS.binding(connection)
                        if trial == 4 {
                            serverBinding = binding
                            let digest = Data(SHA256.hash(data: binding.bytes))
                            connection.send(content: digest, completion: .contentProcessed { error in
                                if let error { fail("could not send reference digest (\(error))") }
                            })
                            return
                        }
                        if peer == .client { clientBinding = binding } else { serverBinding = binding }
                        compareBindings()
                    } catch { fail(String(describing: error)) }
                case .failed(let error), .waiting(let error):
                    if trial == 3, peer == .server { return }
                    if trial == 3, peer == .client, pinCheck == .mismatchedPin, case .tls = error {
                        print("PASS a one-bit change to the DER pin rejected the client handshake (\(error))")
                        next()  // Also cancel a connection that Network puts into waiting after rejection.
                        return
                    }
                    fail("\(peer) failed in trial \(trial) (\(error))")
                default: break
                }
            }
        }
        connection.start(queue: .main)
    }

    private func compareBindings() {
        guard let clientBinding, let serverBinding else { return }
        guard pinCheck == .accepted, clientBinding.bytes == serverBinding.bytes else {
            fail("pin or exporter comparison failed in trial \(trial)")
        }
        print("PASS handshake \(trial) negotiated TLS 1.3 on both peers and matched the 32-byte exporter")
        print("Explicit empty context returned data on client=\(clientBinding.explicitContextWorked), server=\(serverBinding.explicitContextWorked)")
        if let firstBinding {
            guard clientBinding.bytes != firstBinding else { fail("the second handshake repeated the first exporter") }
            print("PASS fresh connections to the same listener produced different exporters")
        } else {
            firstBinding = clientBinding.bytes
        }
        next()
    }
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("FAIL \(message)\n".utf8))
    exit(EXIT_FAILURE)
}

@main
private enum Run {
    @MainActor static func main() {
        let args = CommandLine.arguments
        if args.count >= 2, args[1] == "--pair-interface" {
            guard args.count == 4 || (args.count == 6 && args[4] == "--invitation-file") else {
                fail("expected --pair-interface NAME fixture.cnf [--invitation-file NEW_PATH]")
            }
            let url = args.count == 6 ? URL(fileURLWithPath: args[5]) : nil
            do { try DeviceMode.serve(interface: args[2], config: args[3], invitationFile: url) }
            catch { fail(String(describing: error)) }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30) {
            fail("30-second fixture deadline reached")
        }
        do {
            if args.count == 3, args[1] == "--check-device-protocol" { try DeviceMode.exercise(config: args[2]) }
            guard args.count == 3 else { fail("expected fixture.cnf and OpenSSL peer paths") }
            let trials = try Trials(
                config: CommandLine.arguments[1], referenceExecutable: URL(fileURLWithPath: CommandLine.arguments[2])
            )
            trials.run()
            withExtendedLifetime(trials) { dispatchMain() }
        } catch { fail(String(describing: error)) }
    }
}
