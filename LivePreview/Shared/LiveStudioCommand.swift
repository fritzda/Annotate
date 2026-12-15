import Foundation

struct LiveLaserUpdate: Codable, Sendable {
    enum Phase: String, Codable { case begin, move, end }
    let phase: Phase
    let sequence: UInt64
    var point: LiveInkPoint?

    var isValid: Bool {
        guard sequence > 0 else { return false }
        if phase == .end { return point == nil }
        guard let point else { return false }
        return (0...1).contains(point.x) && (0...1).contains(point.y)
    }
}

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
    var laser: LiveLaserUpdate?

    static func read(_ bytes: Data, epoch: UUID?) -> Self? {
        guard bytes.count <= LiveInk.maximumBytes + 1024, let epoch,
              let command = try? JSONDecoder().decode(Self.self, from: bytes),
              command.kind.hasPrefix("studio."), command.epoch == epoch else { return nil }
        if command.kind == "studio.laser" {
            guard bytes.count <= 512, command.laser?.isValid == true else { return nil }
        }
        if let drawing = command.historyDrawing {
            guard command.kind == "studio.historyResult", drawing.isValid else { return nil }
        } else if bytes.count > LiveInk.maximumBytes { return nil }
        if let status = command.historyStatus,
           !(0...512).contains(status.undoCount) || !(0...512).contains(status.redoCount) { return nil }
        if let stroke = command.stroke, !LiveInk(strokes: [stroke]).isValid { return nil }
        return command
    }
}
