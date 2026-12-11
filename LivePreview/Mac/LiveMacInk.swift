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

    func setVisible(_ value: Bool) {
        if !value { ink.cancelEditing() }
        visible = value
        refresh()
    }

    private func refresh() {
        ink.snapshot = LiveInk(strokes: committed.strokes + [draft, localDraft].compactMap { $0 })
        window.ignoresMouseEvents = !visible || ink.onEdit == nil
        if !visible || (ink.snapshot.strokes.isEmpty && ink.onEdit == nil) { window.orderOut(nil) }
        else if !window.isVisible { window.orderFrontRegardless() }
    }

    func close() {
        ink.cancelEditing()
        ink.onEdit = nil
        committed = LiveInk(strokes: [])
        draft = nil
        localDraft = nil
        refresh()
    }

    final class InkView: NSView {
        var onEdit: ((EditPhase, LiveInkPoint) -> Void)?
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
            guard onEdit != nil, bounds.width > 0, bounds.height > 0,
                  phase == .began || lastPoint != nil else { return }
            let point = convert(event.locationInWindow, from: nil)
            let normalized = LiveInkPoint(x: max(0, min(1, point.x / bounds.width)),
                                          y: max(0, min(1, point.y / bounds.height)))
            lastPoint = phase == .ended ? nil : normalized
            onEdit?(phase, normalized)
        }
        var snapshot = LiveInk(strokes: []) { didSet { needsDisplay = true } }
        override var isOpaque: Bool { false }
        override var isFlipped: Bool { true }

        override func draw(_ dirtyRect: NSRect) {
            // The window server hit-tests transparent windows by their painted shape.
            // One alpha unit keeps the entire editing surface available for mouse-down.
            (onEdit == nil ? NSColor.clear : NSColor.black.withAlphaComponent(1 / 255)).setFill()
            dirtyRect.fill(using: .copy)
            guard let graphics = NSGraphicsContext.current?.cgContext else { return }
            LiveInkRenderer.draw(snapshot.strokes, in: graphics, size: bounds.size)
        }
    }
}
