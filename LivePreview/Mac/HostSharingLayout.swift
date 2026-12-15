import AppKit

/// Keep the sharing controls together at the top. Long connection or pairing messages
/// extend the document and stay reachable when the window is short.
@MainActor
enum HostSharingLayout {
    private final class Rows: NSStackView {
        override var isFlipped: Bool { true }
    }

    static func install(in window: NSWindow, displays: NSPopUpButton, route: NSPopUpButton,
                        action: NSButton, allowSwitching: NSButton, cursorControl: NSButton?,
                        slideControl: NSButton? = nil, text: NSTextField, pairing: LiveMacPairing) {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        window.contentView = scroll

        let rows = Rows()
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.distribution = .fill
        rows.spacing = 12
        rows.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        rows.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = rows
        let clip = scroll.contentView
        NSLayoutConstraint.activate([
            rows.topAnchor.constraint(equalTo: clip.topAnchor),
            rows.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            rows.widthAnchor.constraint(equalTo: clip.widthAnchor)
        ])

        let selectors = NSStackView(views: [displays, route, action])
        selectors.alignment = .centerY
        selectors.distribution = .fill
        selectors.spacing = 10
        displays.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        displays.setContentHuggingPriority(.defaultLow, for: .horizontal)
        for control in [route, action] as [NSView] {
            control.setContentCompressionResistancePriority(.required, for: .horizontal)
            control.setContentHuggingPriority(.required, for: .horizontal)
        }
        text.preferredMaxLayoutWidth = 0
        text.setContentCompressionResistancePriority(.required, for: .vertical)
        rows.addArrangedSubview(selectors)
        rows.addArrangedSubview(allowSwitching)
        if let cursorControl {
            cursorControl.contentTintColor = StudioChrome.mint
            rows.addArrangedSubview(cursorControl)
        }
        if let slideControl { rows.addArrangedSubview(slideControl) }
        rows.addArrangedSubview(text)
        rows.addArrangedSubview(pairing.controls)
        let horizontalInsets = rows.edgeInsets.left + rows.edgeInsets.right
        for row in [selectors, text, pairing.controls] as [NSView] {
            row.widthAnchor.constraint(equalTo: rows.widthAnchor, constant: -horizontalInsets).isActive = true
        }
        window.contentMinSize = NSSize(width: 480, height: 220)
    }
}
