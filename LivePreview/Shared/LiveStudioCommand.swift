import Foundation

struct LiveLaserUpdate: Codable, Sendable {
    enum Phase: String, Codable { case begin, move, end }
    let phase: Phase
    let sequence: UInt64
    var point: LiveInkPoint?
    /// Older peers omit the color and display the original red pointer.
    var rgb: UInt32?

    var isValid: Bool {
        guard sequence > 0 else { return false }
        if phase == .end { return point == nil && rgb == nil }
        guard let point, (rgb ?? 0) <= 0xFFFFFF else { return false }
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

    /// A ready announcement can cross the first slide change. The new history has no native
    /// revisions yet, and the host still needs to answer that initial capability handshake.
    var waitsForInkReset: Bool {
        switch kind {
        case "studio.draft", "studio.clear", "studio.macInkDeclined",
             "studio.historyStep", "studio.historyApplied", "studio.historyRetained": true
        default: false
        }
    }

    static func read(_ bytes: Data, epoch: UUID?) -> Self? {
        guard bytes.count <= LiveInk.maximumBytes + 1024, let epoch,
              let command = try? JSONDecoder().decode(Self.self, from: bytes),
              command.kind.hasPrefix("studio."), command.epoch == epoch else { return nil }
        if command.kind == "studio.laser" || command.laser != nil {
            guard command.kind == "studio.laser", bytes.count <= 512, command.laser?.isValid == true,
                  command.flag == nil, command.stroke == nil, command.payload == nil, command.requestID == nil,
                  command.historyAction == nil, command.historyStatus == nil, command.historyDrawing == nil else { return nil }
        }
        if command.kind.hasPrefix("studio.slide") {
            guard bytes.count <= 512, command.flag == nil, command.stroke == nil, command.historyAction == nil,
                  command.historyStatus == nil, command.historyDrawing == nil, command.requestID == nil else { return nil }
            switch command.kind {
            case "studio.slideRequest", "studio.slideLeave": guard command.payload == nil else { return nil }
            case "studio.slideStep", "studio.slideStatus", "studio.slideInkChoice", "studio.slideInkSettled":
                guard let payload = command.payload, payload.count <= 160 else { return nil }
            default: return nil
            }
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
