import Foundation

/// Identifies one approved attachment and its independent drawing. The label is for presentation only.
struct LiveDisplayDescriptor: Codable, Equatable {
    let id: UUID
    let documentID: UUID
    let name: String
    let width: Double
    let height: Double
    let rotation: Double

    private var isValid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.utf8.count <= 512 &&
        (1...65_536).contains(width) && (1...65_536).contains(height) &&
        (1.0 / 32...32).contains(width / height) && [0, 90, 180, 270].contains(rotation)
    }

    static func validCatalog(_ rows: [Self]) -> Bool {
        rows.count <= 32 && rows.allSatisfy(\.isValid) &&
        Set(rows.map(\.id)).count == rows.count && Set(rows.map(\.documentID)).count == rows.count
    }
}

enum LiveDisplayControl {
    case catalog([LiveDisplayDescriptor])
    case activate(display: UUID, epoch: UUID, ink: LiveInk)
    case acknowledge(display: UUID, epoch: UUID, wantsFrozen: Bool = false, supportsInkReset: Bool = false)
    case resetInk(epoch: UUID, requestID: UUID)
    case inkResetApplied(epoch: UUID, requestID: UUID)
    case select(display: UUID, epoch: UUID)
    case awaitSelection(epoch: UUID)
    case suspended

    private enum Invalid: Error { case message }
    private struct Header: Decodable { let kind: String? }
    private struct Record: Codable {
        let kind: String
        var displays: [LiveDisplayDescriptor]?
        var display: UUID?
        var epoch: UUID?
        var ink: LiveInk?
        var wantsFrozen: Bool?
        var supportsInkReset: Bool?
        var requestID: UUID?
    }

    func encode() throws -> Data {
        let record: Record
        switch self {
        case .catalog(let rows):
            guard LiveDisplayDescriptor.validCatalog(rows) else { throw Invalid.message }
            record = Record(kind: "display.catalog", displays: rows)
        case let .activate(display, epoch, ink):
            guard ink.isValid else { throw Invalid.message }
            record = Record(kind: "display.activate", display: display, epoch: epoch, ink: ink)
        case let .acknowledge(display, epoch, wantsFrozen, supportsInkReset):
            record = Record(kind: "display.acknowledge", display: display, epoch: epoch, wantsFrozen: wantsFrozen ? true : nil,
                            supportsInkReset: supportsInkReset ? true : nil)
        case let .resetInk(epoch, id):
            record = Record(kind: "display.resetInk", epoch: epoch, requestID: id)
        case let .inkResetApplied(epoch, id):
            record = Record(kind: "display.inkResetApplied", epoch: epoch, requestID: id)
        case let .select(display, epoch):
            record = Record(kind: "display.select", display: display, epoch: epoch)
        case .awaitSelection(let epoch):
            record = Record(kind: "display.awaitSelection", epoch: epoch)
        case .suspended:
            record = Record(kind: "display.suspended")
        }
        let data = try JSONEncoder().encode(record)
        guard data.count <= 1024 * 1024 else { throw Invalid.message }
        return data
    }

    /// Other feature controls share the reliable channel and own their individual formats.
    static func decode(_ data: Data) throws -> Self? {
        guard !data.isEmpty, data.count <= 1024 * 1024 else { throw Invalid.message }
        let decoder = JSONDecoder()
        guard let kind = try decoder.decode(Header.self, from: data).kind, kind.hasPrefix("display.")
        else { return nil }
        let record = try decoder.decode(Record.self, from: data)
        switch kind {
        case "display.catalog":
            guard let rows = record.displays, LiveDisplayDescriptor.validCatalog(rows) else { throw Invalid.message }
            return .catalog(rows)
        case "display.activate":
            guard let id = record.display, let epoch = record.epoch, let ink = record.ink, ink.isValid
            else { throw Invalid.message }
            return .activate(display: id, epoch: epoch, ink: ink)
        case "display.acknowledge":
            guard let id = record.display, let epoch = record.epoch else { throw Invalid.message }
            return .acknowledge(display: id, epoch: epoch, wantsFrozen: record.wantsFrozen == true,
                                supportsInkReset: record.supportsInkReset == true)
        case "display.resetInk", "display.inkResetApplied":
            guard data.count <= 512, let epoch = record.epoch, let id = record.requestID else { throw Invalid.message }
            return kind == "display.resetInk" ? .resetInk(epoch: epoch, requestID: id) : .inkResetApplied(epoch: epoch, requestID: id)
        case "display.select":
            guard let id = record.display, let epoch = record.epoch else { throw Invalid.message }
            return .select(display: id, epoch: epoch)
        case "display.awaitSelection":
            guard let epoch = record.epoch else { throw Invalid.message }
            return .awaitSelection(epoch: epoch)
        case "display.suspended": return .suspended
        default: throw Invalid.message
        }
    }
}

enum LiveDisplayPacket {
    static func wrap(_ data: Data, epoch: UUID) -> Data {
        var id = epoch.uuid
        var packet = Data(capacity: 16 + data.count)
        withUnsafeBytes(of: &id) { packet.append(contentsOf: $0) }
        packet.append(data)
        return packet
    }

    static func unwrap(_ data: Data) -> (epoch: UUID, payload: Data)? {
        guard data.count > 16 else { return nil }
        let id = data.withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) }
        return (UUID(uuid: id), Data(data.dropFirst(16)))
    }
}

/// Both messages repaint the live overlay. Only a committed update replaces the stored baseline.
enum LiveDisplayInkUpdate {
    private enum Invalid: Error { case drawing }
    private struct Update: Codable {
        let strokes: [LiveInkStroke]
        let preview: Bool?
        var nativeRevision: UUID?
    }

    static func encode(_ ink: LiveInk, isPreview: Bool) throws -> Data {
        guard ink.isValid else { throw Invalid.drawing }
        let bytes = try JSONEncoder().encode(Update(strokes: ink.strokes, preview: isPreview ? true : nil, nativeRevision: ink.nativeRevision))
        guard bytes.count <= LiveInk.maximumBytes + (isPreview ? 16 : 0) else { throw Invalid.drawing }
        return bytes
    }

    static func read(_ data: Data) -> (ink: LiveInk, isPreview: Bool)? {
        guard data.count <= LiveInk.maximumBytes + 16, let update = try? JSONDecoder().decode(Update.self, from: data)
        else { return nil }
        let ink = LiveInk(strokes: update.strokes, nativeRevision: update.nativeRevision)
        let preview = update.preview == true
        guard ink.isValid, data.count <= LiveInk.maximumBytes + (preview ? 16 : 0) else { return nil }
        return (ink, preview)
    }
}
