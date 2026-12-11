import AppKit

@MainActor
final class LiveMacInk {
    private let window: NSPanel
    private let ink: InkView

    init(screen: NSScreen) {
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
        ink.snapshot = snapshot
        if snapshot.strokes.isEmpty { window.orderOut(nil) }
        else if !window.isVisible { window.orderFrontRegardless() }
    }

    func close() {
        window.orderOut(nil)
        ink.snapshot = LiveInk(strokes: [])
    }

    private final class InkView: NSView {
        var snapshot = LiveInk(strokes: []) { didSet { needsDisplay = true } }
        override var isOpaque: Bool { false }
        override var isFlipped: Bool { true }

        override func draw(_ dirtyRect: NSRect) {
            NSColor.clear.setFill()
            dirtyRect.fill(using: .copy)
            guard let graphics = NSGraphicsContext.current?.cgContext else { return }
            graphics.setLineCap(.round)
            graphics.setLineJoin(.round)
            for stroke in snapshot.strokes {
                guard let first = stroke.points.first else { continue }
                let rgba = stroke.color
                let color = NSColor(srgbRed: rgba[0], green: rgba[1], blue: rgba[2], alpha: rgba[3]).cgColor
                let width = max(0.5, bounds.width * stroke.width)
                let start = CGPoint(x: first.x * bounds.width, y: first.y * bounds.height)
                if stroke.points.count == 1 {
                    graphics.setFillColor(color)
                    graphics.fillEllipse(in: CGRect(x: start.x - width/2, y: start.y - width/2, width: width, height: width))
                    continue
                }
                graphics.setStrokeColor(color)
                graphics.setLineWidth(width)
                graphics.beginPath()
                graphics.move(to: start)
                for point in stroke.points.dropFirst() {
                    graphics.addLine(to: CGPoint(x: point.x * bounds.width, y: point.y * bounds.height))
                }
                graphics.strokePath()
            }
        }
    }
}
