import CryptoKit
import Foundation

enum PairedControl: String, CaseIterable {
    case cursor, slides
}

/// Mac-local opt-outs for one pairing. The settings key is independent of discovery and authentication.
struct PairedControlSettings {
    private let defaults: UserDefaults
    private let key: String
    private var disabled: Set<String>

    init(peer: LivePairRecord, defaults: UserDefaults) {
        self.defaults = defaults
        let tag = HMAC<SHA256>.authenticationCode(for: Data("Annotate Live local control settings 1".utf8),
                                                  using: SymmetricKey(data: peer.secret))
        key = "studio.pairedControls." + Data(tag.prefix(16)).base64EncodedString()
        if let stored = defaults.object(forKey: key) {
            disabled = Set(stored as? [String] ?? PairedControl.allCases.map(\.rawValue))
        } else {
            disabled = []
        }
    }

    subscript(control: PairedControl) -> Bool {
        get { !disabled.contains(control.rawValue) }
        set {
            if newValue { disabled.remove(control.rawValue) } else { disabled.insert(control.rawValue) }
            if disabled.isEmpty { forget() }
            else { defaults.set(disabled.sorted(), forKey: key) }
        }
    }

    func forget() { defaults.removeObject(forKey: key) }
}
