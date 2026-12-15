import Foundation

/// Non-display commands are authorized against the display epoch on the receiving end.
struct LiveStudioCommand: Codable, Sendable {
    let kind: String
    let epoch: UUID
    var flag: Bool?
    var stroke: LiveInkStroke?
    var payload: Data?
    var historyAction: LiveHistoryAction?
    var historyStatus: LiveHistoryStatus?
    var historyDrawing: LiveInk?
    var requestID: UUID?

    static func read(_ bytes: Data, epoch: UUID?) -> Self? {
        guard bytes.count <= LiveInk.maximumBytes + 1024, let epoch,
              let command = try? JSONDecoder().decode(Self.self, from: bytes),
              command.kind.hasPrefix("studio."), command.epoch == epoch else { return nil }
        if let drawing = command.historyDrawing {
            guard command.kind == "studio.historyResult", drawing.isValid else { return nil }
        } else if bytes.count > LiveInk.maximumBytes { return nil }
        if let status = command.historyStatus,
           !(0...512).contains(status.undoCount) || !(0...512).contains(status.redoCount) { return nil }
        if let stroke = command.stroke, !LiveInk(strokes: [stroke]).isValid { return nil }
        return command
    }
}
