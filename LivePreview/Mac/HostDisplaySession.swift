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
        let result = LiveInk(strokes: drawing.strokes + [stroke], nativeRevision: drawing.nativeRevision)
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
            let candidate = LiveInk(strokes: result.strokes + [mark], nativeRevision: result.nativeRevision)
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
        let history: LiveInkHistory
        var drawing: LiveInk { history.drawing }
    }

    private var documents = [Document]()
    private var awaitingLocalApproval = [Document]()
    private var permitted = Set<UUID>()
    private(set) var selection: UUID?
    private(set) var epoch = UUID()
    private var acknowledged = false
    private var supportsInkReset = false
    private var pendingInkReset: UUID?
    // The local Share grant owns this choice. A new transport or display epoch cannot start capture.
    var videoFrozen = false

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
        documents.append(Document(grant: grant, descriptor: descriptor, history: parked?.history ?? LiveInkHistory()))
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
        supportsInkReset = false
        pendingInkReset = nil
    }

    mutating func acknowledge(display: UUID, epoch: UUID, wantsFrozen: Bool = false, supportsInkReset: Bool = false) -> Bool {
        guard selection == display, self.epoch == epoch, !acknowledged else { return false }
        acknowledged = true
        self.supportsInkReset = supportsInkReset
        if wantsFrozen { videoFrozen = true }
        return true
    }

    func isAcknowledged(epoch: UUID) -> Bool { acknowledged && selection != nil && self.epoch == epoch }
    func acceptsInk(epoch: UUID) -> Bool { isAcknowledged(epoch: epoch) && pendingInkReset == nil }

    /// The ordered acknowledgement fences every iPad edit from the previous slide, including a
    /// preview or the final Pencil-up that hadn't reached the Mac when the slide changed.
    mutating func beginSlide(epoch: UUID) -> LiveDisplayControl? {
        guard isAcknowledged(epoch: epoch), let doc = active else { return nil }
        doc.history.startNewSlide()
        if supportsInkReset {
            let id = UUID()
            pendingInkReset = id
            return .resetInk(epoch: epoch, requestID: id)
        }
        // Older iPads only replace their entire editable canvas during a display activation.
        rotateEpoch()
        return .activate(display: doc.descriptor.id, epoch: self.epoch, ink: doc.drawing)
    }

    mutating func appliedInkReset(epoch: UUID, requestID: UUID) -> Bool {
        guard isAcknowledged(epoch: epoch), pendingInkReset == requestID else { return false }
        pendingInkReset = nil
        return true
    }

    mutating func clearAuthorizedDrawings() {
        for index in documents.indices where permitted.contains(documents[index].descriptor.id) {
            documents[index].history.record(LiveInk(strokes: []))
        }
    }

    @discardableResult
    func replaceActiveDrawing(_ drawing: LiveInk) -> Bool { active?.history.record(drawing) ?? false }

    @discardableResult
    func moveHistory(_ action: LiveHistoryAction) -> Bool { active?.history.move(action) ?? false }
}

/// Each entry owns only the changed run of strokes. Common prefixes and suffixes, including
/// the native layer beneath an edited vector, never accumulate as copies of the whole board.
final class LiveInkHistory {
    private struct Change {
        let index: Int
        let removed: [LiveInkStroke]
        let inserted: [LiveInkStroke]
        let before: UUID?
        let after: UUID?
        let cost: Int

        init(from old: LiveInk, to new: LiveInk) {
            let a = old.strokes, b = new.strokes
            let limit = min(a.count, b.count)
            var prefix = 0, suffix = 0
            while prefix < limit && a[prefix] == b[prefix] { prefix += 1 }
            while suffix < limit - prefix && a[a.count - suffix - 1] == b[b.count - suffix - 1] { suffix += 1 }
            index = prefix
            removed = Array(a[prefix..<(a.count - suffix)])
            inserted = Array(b[prefix..<(b.count - suffix)])
            before = old.nativeRevision
            after = new.nativeRevision
            cost = 128 + Self.bytes(removed) + Self.bytes(inserted)
        }

        private static func bytes(_ strokes: [LiveInkStroke]) -> Int {
            strokes.reduce(0) { size, stroke in
                size + 128 + stroke.points.count * MemoryLayout<LiveInkPoint>.stride + stroke.color.count * MemoryLayout<Double>.stride
            }
        }

        func apply(to drawing: LiveInk, undo: Bool) -> LiveInk {
            let oldCount = undo ? inserted.count : removed.count
            var marks = drawing.strokes
            marks.replaceSubrange(index..<(index + oldCount), with: undo ? removed : inserted)
            return LiveInk(strokes: marks, nativeRevision: undo ? before : after)
        }
    }

    private let maxChanges: Int
    private let maxBytes: Int
    private var changes = [Change]()
    private var cursor = 0
    private(set) var retainedBytes = 0
    private(set) var drawing = LiveInk(strokes: [])
    var status: LiveHistoryStatus { LiveHistoryStatus(undoCount: cursor, redoCount: changes.count - cursor) }

    init(maxChanges: Int = 512, maxBytes: Int = 16 * 1024 * 1024) {
        self.maxChanges = maxChanges
        self.maxBytes = maxBytes
    }

    func startNewSlide() {
        drawing = LiveInk(strokes: [])
        changes.removeAll()
        cursor = 0
        retainedBytes = 0
    }

    @discardableResult
    func record(_ next: LiveInk) -> Bool {
        guard drawing != next else { return false }
        let change = Change(from: drawing, to: next)
        remove(cursor..<changes.count)
        changes.append(change)
        retainedBytes += change.cost
        cursor += 1
        drawing = next
        while changes.count > maxChanges || retainedBytes > maxBytes { remove(0..<1) }
        return true
    }

    @discardableResult
    func move(_ action: LiveHistoryAction) -> Bool {
        switch action {
        case .undo where cursor > 0:
            cursor -= 1
            drawing = changes[cursor].apply(to: drawing, undo: true)
        case .redo where cursor < changes.count:
            drawing = changes[cursor].apply(to: drawing, undo: false)
            cursor += 1
        default: return false
        }
        return true
    }

    /// Keep both ends of the navigable range within the iPad's bounded native stroke archive.
    func limitNativeHistory(to retained: Set<UUID>) {
        if let last = changes[..<cursor].lastIndex(where: { $0.before.map { !retained.contains($0) } == true }) {
            remove(0..<(last + 1))
        }
        if let first = changes[cursor...].firstIndex(where: { $0.after.map { !retained.contains($0) } == true }) {
            remove(first..<changes.count)
        }
    }

    /// A refused Mac addition never became an editable mark. Strip it from every affected
    /// entry, retaining real iPad edits that arrived while its acknowledgement was in flight.
    func discardMacStroke(_ id: UUID) {
        guard drawing.strokes.contains(where: { $0.macID == id }) else { return }
        let oldChanges = changes, position = cursor
        while move(.undo) {}
        func removing(_ ink: LiveInk) -> LiveInk {
            LiveInk(strokes: ink.strokes.filter { $0.macID != id }, nativeRevision: ink.nativeRevision)
        }
        var source = drawing
        drawing = removing(source)
        changes.removeAll()
        retainedBytes = 0
        var replay = 0
        for (index, change) in oldChanges.enumerated() {
            source = change.apply(to: source, undo: false)
            if record(removing(source)), index >= position { replay += 1 }
        }
        for _ in 0..<replay { _ = move(.undo) }
    }

    private func remove(_ range: Range<Int>) {
        for change in changes[range] { retainedBytes -= change.cost }
        cursor -= max(0, min(cursor, range.upperBound) - range.lowerBound)
        changes.removeSubrange(range)
    }
}
