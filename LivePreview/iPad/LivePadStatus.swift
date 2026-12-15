import Foundation
import QuartzCore

@MainActor
enum LivePadStartup {
    enum Stage: String, Encodable {
        case appStarted, sceneCreated, restoredScene
    }

    private static let startedAt = Date()
    private static var stages = [Stage]()

    static func mark(_ stage: Stage) {
        guard !stages.contains(stage) else { return }
        stages.append(stage)
        if stage == .appStarted && !LiveDevelopmentInvitations.enabled {
            // Discard an unconsumed file from a previously installed development build.
            let old = FileManager.default.temporaryDirectory.appendingPathComponent("live-invitation.json")
            try? FileManager.default.removeItem(at: old)
        }
        struct Milestones: Encodable {
            let startedAt: Date
            let updatedAt: Date
            let stages: [Stage]
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let marker = Milestones(startedAt: startedAt, updatedAt: Date(), stages: stages)
        do {
            let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
                                                        appropriateFor: nil, create: true)
            try encoder.encode(marker).write(to: directory.appendingPathComponent("live-startup.json"), options: .atomic)
        } catch {
            FileHandle.standardError.write(Data("Annotate Live could not save its startup status.\n".utf8))
        }
        FileHandle.standardError.write(Data("Annotate Live startup: \(stage.rawValue)\n".utf8))
    }
}

#if ANNOTATE_DEVELOPMENT_INVITATIONS
struct LivePadInvitation: Decodable {
    let runID: String
    let invitation: String

    static func take() throws -> Self? {
        guard LiveDevelopmentInvitations.enabled else { return nil }
        let files = FileManager.default
        let url = files.temporaryDirectory.appendingPathComponent("live-invitation.json")
        guard files.fileExists(atPath: url.path) else { return nil }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        // Keep the open descriptor, then unlink before parsing or attempting a connection.
        try files.removeItem(at: url)
        guard let bytes = try handle.read(upToCount: 2049), bytes.count <= 2048 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let envelope = try JSONDecoder().decode(Self.self, from: bytes)
        guard (1...128).contains(envelope.runID.utf8.count),
              envelope.runID.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) ||
                  (48...57).contains($0) || [45, 46, 95].contains($0) }) else { throw CocoaError(.fileReadCorruptFile) }
        return envelope
    }
}

#endif

@MainActor
final class LivePadStatus {
    struct Record: Encodable {
        let runID: String
        var state = "connecting"
        var reason: String?
        var phase = "authenticating"
        var authenticated = false
        var pauseCount = 0
        var resumeCount = 0
        var challenge: ChallengeDiagnostics?
        var receivedFrames = 0
        var videoMode: String?
        var mediaRoute: String?
        var bluetoothControl: LiveBluetoothTraffic?
        var bluetoothStage: String?
        var bluetoothInkPreviewRoundTripMs: Int?
        var decodedFrames = 0
        var renderedFrames = 0
        var changedFrames: Int?
        var videoWidth = 0
        var videoHeight = 0
        var pencilContacts = 0
        var fingerContacts = 0
        var strokeCount = 0
        var updatedAt = Date()
    }

    var record: Record
    private let destination: URL
    private let encoder: JSONEncoder
    private var previousWrite = -Double.infinity
    private var delayed: Task<Void, Never>?

    init(runID: String) {
        record = Record(runID: runID)
        destination = URL.documentsDirectory.appendingPathComponent("live-status.json")
        encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
    }

    func save(immediately: Bool = false) {
        let now = CACurrentMediaTime()
        let wait = 1 - (now - previousWrite)
        if immediately || wait <= 0 {
            delayed?.cancel()
            delayed = nil
            record.updatedAt = Date()
            if record.bluetoothControl != nil { record.bluetoothControl = LivePadBluetoothTransport.shared.traffic }
            previousWrite = now
            if let data = try? encoder.encode(record) { try? data.write(to: destination, options: .atomic) }
        } else if delayed == nil {
            delayed = Task { [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled else { return }
                self?.save(immediately: true)
            }
        }
    }
}
