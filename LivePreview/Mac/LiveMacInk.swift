import AppKit

@MainActor
final class LiveMacInk {
    private let window: NSPanel
    private let ink: InkView

    enum EditPhase { case began, changed, ended }
    func setEditor(_ callback: ((EditPhase, LiveInkPoint) -> Void)?) {
        ink.onEdit = callback
        window.ignoresMouseEvents = callback == nil || !visible
        refresh()
    }

    private var committed = LiveInk(strokes: [])
    private var draft: LiveInkStroke?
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

    func setVisible(_ value: Bool) {
        visible = value
        refresh()
    }

    private func refresh() {
        ink.snapshot = LiveInk(strokes: committed.strokes + (draft.map { [$0] } ?? []))
        window.ignoresMouseEvents = !visible || ink.onEdit == nil
        if !visible || (ink.snapshot.strokes.isEmpty && ink.onEdit == nil) { window.orderOut(nil) }
        else if !window.isVisible { window.orderFrontRegardless() }
    }

    func close() {
        ink.onEdit = nil
        committed = LiveInk(strokes: [])
        draft = nil
        refresh()
    }

    private final class InkView: NSView {
        var onEdit: ((EditPhase, LiveInkPoint) -> Void)?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { handle(.began, event) }
        override func mouseDragged(with event: NSEvent) { handle(.changed, event) }
        override func mouseUp(with event: NSEvent) { handle(.ended, event) }
        private func handle(_ phase: EditPhase, _ event: NSEvent) {
            guard bounds.width > 0, bounds.height > 0 else { return }
            let point = convert(event.locationInWindow, from: nil)
            onEdit?(phase, LiveInkPoint(x: max(0, min(1, point.x / bounds.width)),
                                        y: max(0, min(1, point.y / bounds.height))))
        }
        var snapshot = LiveInk(strokes: []) { didSet { needsDisplay = true } }
        override var isOpaque: Bool { false }
        override var isFlipped: Bool { true }

        override func draw(_ dirtyRect: NSRect) {
            NSColor.clear.setFill()
            dirtyRect.fill(using: .copy)
            guard let graphics = NSGraphicsContext.current?.cgContext else { return }
            LiveInkRenderer.draw(snapshot.strokes, in: graphics, size: bounds.size)
        }
    }
}
