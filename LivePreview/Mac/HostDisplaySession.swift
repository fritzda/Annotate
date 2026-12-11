import AppKit
import ColorSync

/// Retain Mac additions across iPad snapshots that were already in flight when the mouse
/// was released. Once a committed snapshot contains its ID, future edits can remove it.
struct MacInkAdditions {
    private var epoch: UUID?
    private var pending = [LiveInkStroke]()

    mutating func add(_ stroke: LiveInkStroke, to drawing: LiveInk, epoch: UUID) -> LiveInk? {
        if epoch != self.epoch { pending = []; self.epoch = epoch }
        guard stroke.macID != nil else { return nil }
        let result = LiveInk(strokes: drawing.strokes + [stroke])
        guard (try? LiveDisplayInkUpdate.encode(result, isPreview: false)) != nil else { return nil }
        pending.append(stroke)
        return result
    }

    mutating func merge(_ drawing: LiveInk, epoch: UUID, preview: Bool) -> LiveInk {
        guard self.epoch == epoch, !pending.isEmpty else { return drawing }
        let present = Set(drawing.strokes.compactMap(\.macID))
        if !preview { pending.removeAll { $0.macID.map(present.contains) == true } }
        var result = drawing
        for mark in pending where mark.macID.map(present.contains) != true {
            let candidate = LiveInk(strokes: result.strokes + [mark])
            if (try? LiveDisplayInkUpdate.encode(candidate, isPreview: preview)) != nil { result = candidate }
        }
        return result
    }

    mutating func reject(_ id: UUID, epoch: UUID) -> Bool {
        guard self.epoch == epoch, let index = pending.firstIndex(where: { $0.macID == id }) else { return false }
        pending.remove(at: index)
        return true
    }
}

/// One particular attachment, display mode and coordinate system approved at the Mac.
struct HostDisplayGrant: Equatable {
    let id: CGDirectDisplayID
    let uuid: String
    let name: String
    let mode: Int32
    let frame: CGRect
    let quartzBounds: CGRect
    let pixels: CGSize
    let backingScale: CGFloat
    let rotation: Double

    func sameAttachment(as other: Self) -> Bool { id == other.id && uuid == other.uuid }

    @MainActor
    static func screenID(_ screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    @MainActor
    static func current(_ screen: NSScreen) -> Self? {
        guard let id = screenID(screen), CGDisplayIsActive(id) != 0, CGDisplayIsOnline(id) != 0,
              CGDisplayIsAsleep(id) == 0, CGDisplayIsInMirrorSet(id) == 0,
              let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
              let mode = CGDisplayCopyDisplayMode(id) else { return nil }
        let name = screen.localizedName.trimmingCharacters(in: .whitespacesAndNewlines)
        let size = screen.frame.size
        let rotation = (CGDisplayRotation(id) + 360).truncatingRemainder(dividingBy: 360)
        guard (1...65_536).contains(size.width), (1...65_536).contains(size.height),
              (1.0 / 32...32).contains(size.width / size.height), [0, 90, 180, 270].contains(rotation) else { return nil }
        return Self(id: id, uuid: CFUUIDCreateString(nil, uuid) as String,
                    name: name.isEmpty || name.utf8.count > 512 ? "Display" : name,
                    mode: mode.ioDisplayModeID, frame: screen.frame, quartzBounds: CGDisplayBounds(id),
                    pixels: CGSize(width: mode.pixelWidth, height: mode.pixelHeight),
                    backingScale: screen.backingScaleFactor, rotation: rotation)
    }

    @MainActor
    static var canShare: Bool {
        guard CGPreflightScreenCaptureAccess(), let login = CGSessionCopyCurrentDictionary() as? [String: Any]
        else { return false }
        return login[kCGSessionOnConsoleKey as String] as? Bool == true && login["CGSSessionScreenIsLocked"] as? Bool != true
    }

    @MainActor
    func authorizedScreen() -> NSScreen? {
        guard Self.canShare else { return nil }
        return NSScreen.screens.first { Self.current($0) == self }
    }
}

/// Grant handles stay opaque and per-session, even when two monitors advertise the same name.
struct HostDisplaySession {
    struct Document {
        let grant: HostDisplayGrant
        let descriptor: LiveDisplayDescriptor
        var drawing = LiveInk(strokes: [])
    }

    private var documents = [Document]()
    private var awaitingLocalApproval = [Document]()
    private var permitted = Set<UUID>()
    private(set) var selection: UUID?
    private(set) var epoch = UUID()
    private var acknowledged = false

    var active: Document? { documents.first { $0.descriptor.id == selection } }
    var catalog: [LiveDisplayDescriptor] { documents.map(\.descriptor).filter { permitted.contains($0.id) } }

    mutating func authorize(_ grant: HostDisplayGrant) -> UUID {
        if let existing = documents.first(where: { $0.grant == grant }) {
            permitted.insert(existing.descriptor.id)
            return existing.descriptor.id
        }
        let parked = awaitingLocalApproval.firstIndex { $0.grant.sameAttachment(as: grant) }
            .map { awaitingLocalApproval.remove(at: $0) }
        let descriptor = LiveDisplayDescriptor(id: UUID(), documentID: parked?.descriptor.documentID ?? UUID(), name: grant.name,
                                              width: grant.frame.width, height: grant.frame.height, rotation: grant.rotation)
        documents.append(Document(grant: grant, descriptor: descriptor, drawing: parked?.drawing ?? LiveInk(strokes: [])))
        permitted.insert(descriptor.id)
        return descriptor.id
    }

    mutating func restrict(to handle: UUID?) {
        permitted = handle.map { [$0] } ?? []
        if selection != handle { selection = nil; acknowledged = false }
    }

    @discardableResult
    mutating func reconcile(attached: [HostDisplayGrant]) -> Set<UUID> {
        let changed = documents.filter { !attached.contains($0.grant) }
        let invalid = Set(changed.map(\.descriptor.id))
        // A continuously attached monitor can keep its normalized marks through a
        // mode change after local reapproval. A physical removal retires its document.
        awaitingLocalApproval.append(contentsOf: changed)
        awaitingLocalApproval.removeAll { doc in !attached.contains { $0.sameAttachment(as: doc.grant) } }
        documents.removeAll { invalid.contains($0.descriptor.id) }
        permitted.subtract(invalid)
        if let selection, invalid.contains(selection) { self.selection = nil; acknowledged = false }
        return invalid
    }

    @discardableResult
    mutating func select(_ handle: UUID) -> Bool {
        guard permitted.contains(handle) else { return false }
        selection = handle
        rotateEpoch()
        return true
    }

    mutating func rotateEpoch() {
        epoch = UUID()
        acknowledged = false
    }

    mutating func acknowledge(display: UUID, epoch: UUID) -> Bool {
        guard selection == display, self.epoch == epoch, !acknowledged else { return false }
        acknowledged = true
        return true
    }

    func acceptsInk(epoch: UUID) -> Bool { acknowledged && selection != nil && self.epoch == epoch }

    mutating func clearAuthorizedDrawings() {
        for index in documents.indices where permitted.contains(documents[index].descriptor.id) {
            documents[index].drawing = LiveInk(strokes: [])
        }
    }

    mutating func replaceActiveDrawing(_ drawing: LiveInk) {
        guard let index = documents.firstIndex(where: { $0.descriptor.id == selection }) else { return }
        documents[index].drawing = drawing
    }
}
