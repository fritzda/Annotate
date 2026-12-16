import AppKit

@MainActor
final class LiveMacInk {
    private let window: NSPanel
    private let ink: InkView

    enum EditPhase { case began, changed, ended, cancelled }
    func setEditor(_ callback: ((EditPhase, LiveInkPoint) -> Void)?) {
        ink.cancelEditing()
        ink.onEdit = callback
        if callback == nil { localDraft = nil }
        refresh()
    }

    private var committed = LiveInk(strokes: [])
    private var draft: LiveInkStroke?
    private var localDraft: LiveInkStroke?
    private var visible: Bool

    init(screen: NSScreen, visible: Bool = true) {
        self.visible = visible
        let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        window = panel
        ink = InkView(frame: CGRect(origin: .zero, size: screen.frame.size))
        panel.contentView = ink
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isExcludedFromWindowsMenu = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        panel.setFrame(screen.frame, display: false)
    }

    func show(_ snapshot: LiveInk) {
        committed = snapshot
        refresh()
    }

    func showDraft(_ stroke: LiveInkStroke?) {
        draft = stroke
        refresh()
    }

    func showLocalDraft(_ stroke: LiveInkStroke?) {
        localDraft = stroke
        refresh()
    }

    func clearForSlideChange() {
        ink.cancelEditing()
        committed = LiveInk(strokes: [])
        draft = nil
        localDraft = nil
        refresh()
    }

    func setSlideInkHeld(_ held: Bool) {
        ink.editingHeld = held
    }

    func showLaser(_ dot: LiveLaserDot?) {
        let wasVisible = ink.laserDot != nil
        ink.laserDot = dot
        if wasVisible != (dot != nil) { updateWindow() }
    }

    func setVisible(_ value: Bool) {
        if !value { ink.cancelEditing() }
        visible = value
        refresh()
    }

    private func refresh() {
        ink.snapshot = LiveInk(strokes: committed.strokes + [draft, localDraft].compactMap { $0 })
        ink.annotationsVisible = visible
        updateWindow()
    }

    private func updateWindow() {
        window.ignoresMouseEvents = !visible || ink.onEdit == nil
        let needsInk = visible && (!ink.snapshot.strokes.isEmpty || ink.onEdit != nil)
        if !needsInk && ink.laserDot == nil { window.orderOut(nil) }
        else if !window.isVisible { window.orderFrontRegardless() }
    }

    func close() {
        ink.cancelEditing()
        ink.onEdit = nil
        committed = LiveInk(strokes: [])
        draft = nil
        localDraft = nil
        ink.laserDot = nil
        refresh()
    }

    final class InkView: NSView {
        var onEdit: ((EditPhase, LiveInkPoint) -> Void)?
        var editingHeld = false { didSet { if editingHeld && !oldValue { cancelEditing() } } }
        private var lastPoint: LiveInkPoint?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { handle(.began, event) }
        override func mouseDragged(with event: NSEvent) { handle(.changed, event) }
        override func mouseUp(with event: NSEvent) { handle(.ended, event) }
        func cancelEditing() {
            if let lastPoint { onEdit?(.cancelled, lastPoint) }
            lastPoint = nil
        }
        private func handle(_ phase: EditPhase, _ event: NSEvent) {
            guard !editingHeld, onEdit != nil, bounds.width > 0, bounds.height > 0,
                  phase == .began || lastPoint != nil else { return }
            let point = convert(event.locationInWindow, from: nil)
            let normalized = LiveInkPoint(x: max(0, min(1, point.x / bounds.width)),
                                          y: max(0, min(1, point.y / bounds.height)))
            lastPoint = phase == .ended ? nil : normalized
            onEdit?(phase, normalized)
        }
        var snapshot = LiveInk(strokes: []) { didSet { needsDisplay = true } }
        var annotationsVisible = true
        var laserDot: LiveLaserDot? {
            didSet {
                guard laserDot != oldValue else { return }
                for point in [oldValue?.point, laserDot?.point].compactMap({ $0 }) {
                    setNeedsDisplay(LiveInkRenderer.laserBounds(at: point, size: bounds.size).insetBy(dx: -1, dy: -1))
                }
            }
        }
        override var isOpaque: Bool { false }
        override var isFlipped: Bool { true }

        override func draw(_ dirtyRect: NSRect) {
            // The window server hit-tests transparent windows by their painted shape.
            // One alpha unit keeps the entire editing surface available for mouse-down.
            (onEdit == nil || !annotationsVisible ? NSColor.clear : NSColor.black.withAlphaComponent(1 / 255)).setFill()
            dirtyRect.fill(using: .copy)
            guard let graphics = NSGraphicsContext.current?.cgContext else { return }
            if annotationsVisible { LiveInkRenderer.draw(snapshot.strokes, in: graphics, size: bounds.size) }
            if let laserDot { LiveInkRenderer.drawLaser(laserDot, in: graphics, size: bounds.size) }
        }
    }
}

/// Only an explicit touch-down can light the dot. Late motion cannot re-arm a released or expired contact.
@MainActor
final class LiveLaserPointer {
    private let show: (LiveLaserDot?) -> Void
    private var epoch: UUID?
    private var sequence: UInt64 = 0
    private var deadline: ContinuousClock.Instant?
    private var expiry: Task<Void, Never>?

    init(show: @escaping (LiveLaserDot?) -> Void) { self.show = show }

    func bind(to epoch: UUID?) {
        guard self.epoch != epoch else { return }
        clear()
        self.epoch = epoch
        sequence = 0
    }

    func receive(_ update: LiveLaserUpdate, epoch: UUID) {
        guard self.epoch == epoch, update.isValid, update.sequence > sequence else { return }
        sequence = update.sequence
        let now = ContinuousClock.now
        if let deadline, now >= deadline { clear() }
        if update.phase == .end { clear(); return }
        guard update.phase == .begin || deadline != nil, let point = update.point else { return }
        show(LiveLaserDot(point: point, rgb: update.rgb ?? 0xFF1F29))
        deadline = now + .seconds(1)
        guard expiry == nil else { return }
        expiry = Task { [weak self] in
            while let deadline = self?.deadline {
                do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                if self?.deadline == deadline { self?.clear(); return }
            }
        }
    }

    private func clear() {
        expiry?.cancel()
        expiry = nil
        if deadline != nil { show(nil) }
        deadline = nil
    }
}
