import Foundation

/// Each feature declares its key and fallback at the point its settings are defined.
struct StudioPreference<Value: Codable> {
    let key: String
    let fallback: Value
    let defaults: UserDefaults

    init(_ name: String, default fallback: Value, defaults: UserDefaults = .standard) {
        key = "annotate.studio." + name
        self.fallback = fallback
        self.defaults = defaults
    }

    var value: Value {
        get {
            guard let data = defaults.data(forKey: key),
                  let value = try? JSONDecoder().decode(Value.self, from: data) else { return fallback }
            return value
        }
        nonmutating set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            defaults.set(data, forKey: key)
        }
    }
}
