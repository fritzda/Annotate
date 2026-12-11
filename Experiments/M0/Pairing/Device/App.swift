import SwiftUI

@main
struct PairingProbeApp: App {
    private static let result: String = {
        let args = ProcessInfo.processInfo.arguments
        func argument(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        guard let step = argument("-M0Step"), let runID = argument("-M0RunID"),
              let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return "Ready for a Mac fixture."
        }
        return M0RunVerifier(step, runID, directory)
    }()

    var body: some Scene {
        WindowGroup { Text(Self.result).padding() }
    }
}
