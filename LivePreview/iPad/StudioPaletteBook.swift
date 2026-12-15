import Foundation

/// The first three fields keep the on-disk format used by the original five-swatch toolbar.
struct StudioPaletteBook: Codable {
    struct BuiltIn: Sendable {
        let name: String
        let hex: [UInt32]
    }
    struct Saved: Codable, Identifiable {
        let id: UUID
        let name: String
        var colors: [UInt32]
    }
    static let presets = [
        BuiltIn(name: "Essentials", hex: [0xE23845, 0xFAAF20, 0x1767D5, 0x1BA75B, 0xFFFFFF]),
        BuiltIn(name: "Neon", hex: [0xB5EE00, 0xF5379D, 0x10DAEA, 0x9C54F6, 0xFF7800]),
        BuiltIn(name: "Dusk", hex: [0xFF705D, 0xFFAF22, 0xD94393, 0x8052D7, 0x17B3A4]),
        BuiltIn(name: "Pastel", hex: [0xFFA987, 0x78DDBE, 0x8FC9FA, 0xBCABF7, 0xF4DA84]),
        BuiltIn(name: "Contrast", hex: [0xFFFFFF, 0x17191B, 0xF0CD16, 0x3167A4, 0xD85C46])
    ]
    var palette = 0
    var slot = 0
    private var edits: [String: UInt32] = [:]
    private var additions: [String: [UInt32]]?
    private(set) var saved: [Saved]?
    private(set) var customID: UUID?

    init() {}

    private var customIndex: Int? { saved?.firstIndex { $0.id == customID } }
    var name: String { customIndex.flatMap { saved?[$0].name } ?? Self.presets[palette].name }
    var identity: String { customID?.uuidString ?? String(palette) }
    func presetColors(_ index: Int) -> [UInt32] {
        Self.presets[index].hex.enumerated().map { edits["\(index).\($0.offset)"] ?? $0.element } + (additions?[String(index)] ?? [])
    }
    var colors: [UInt32] { customIndex.flatMap { saved?[$0].colors } ?? presetColors(palette) }

    mutating func normalize() {
        if !Self.presets.indices.contains(palette) { palette = 0 }
        if customIndex.flatMap({ saved?[$0].colors.isEmpty }) != false { customID = nil }
        if !colors.indices.contains(slot) { slot = 0 }
    }
    mutating func choose(preset index: Int) {
        guard Self.presets.indices.contains(index) else { return }
        palette = index
        customID = nil
        normalize()
    }
    mutating func choose(custom id: UUID) {
        guard saved?.contains(where: { $0.id == id }) == true else { return }
        customID = id
        normalize()
    }
    mutating func replaceColor(at index: Int, with rgb: UInt32) {
        guard colors.indices.contains(index) else { return }
        if let customIndex { saved?[customIndex].colors[index] = rgb }
        else if Self.presets[palette].hex.indices.contains(index) { edits["\(palette).\(index)"] = rgb }
        else { additions?[String(palette)]?[index - Self.presets[palette].hex.count] = rgb }
    }
    mutating func add(_ rgb: UInt32) {
        slot = colors.count
        if let customIndex { saved?[customIndex].colors.append(rgb) }
        else {
            if additions == nil { additions = [:] }
            additions?[String(palette), default: []].append(rgb)
        }
    }
    func availableName(_ name: String) -> String? {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !(Self.presets.map(\.name) + (saved ?? []).map(\.name)).contains(where: {
            $0.localizedCaseInsensitiveCompare(clean) == .orderedSame
        }) else { return nil }
        return clean
    }
    @discardableResult mutating func saveAs(_ name: String) -> Bool {
        guard let clean = availableName(name) else { return false }
        let entry = Saved(id: UUID(), name: clean, colors: colors)
        if saved == nil { saved = [] }
        saved?.append(entry)
        customID = entry.id
        return true
    }
    mutating func removeCurrentCustom() {
        guard let id = customID else { return }
        saved?.removeAll { $0.id == id }
        customID = nil
        normalize()
    }
}
