import Foundation

/// Non-display commands are authorized against the display epoch on the receiving end.
struct LiveStudioCommand: Codable, Sendable {
    let kind: String
    let epoch: UUID
    var flag: Bool?
    var stroke: LiveInkStroke?
    var payload: Data?

    static func read(_ bytes: Data, epoch: UUID?) -> Self? {
        guard bytes.count <= 512 * 1024, let epoch,
              let command = try? JSONDecoder().decode(Self.self, from: bytes),
              command.kind.hasPrefix("studio."), command.epoch == epoch else { return nil }
        if let stroke = command.stroke, !LiveInk(strokes: [stroke]).isValid { return nil }
        return command
    }
}
