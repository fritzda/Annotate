import SwiftUI
import UIKit

@MainActor
final class StudioHover: NSObject, LiveStudioFeature {
    private let size = StudioPreference("hoverMultiplier", default: 1.0)
    private unowned let studio: LiveStudioPad
    private let ring = UIView()
    private var position: CGPoint?
    required init(studio: LiveStudioPad) {
        self.studio = studio
        super.init()
        ring.backgroundColor = .clear
        ring.isUserInteractionEnabled = false
        ring.layer.borderWidth = 1.5
        ring.layer.shadowColor = UIColor.black.cgColor
        ring.layer.shadowRadius = 1.5
        ring.layer.shadowOpacity = 0.6
        ring.layer.shadowOffset = .zero
        ring.isHidden = true
        studio.surface.addSubview(ring)
        studio.surface.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
    }
    var multiplier: Double {
        get { max(0.5, min(3, size.value)) }
        set {
            size.value = max(0.5, min(3, newValue))
            studio.refresh()
        }
    }

    func items(in section: StudioMenuSection) -> [UIMenuElement] {
        guard section == .settings else { return [] }
        return [UIAction(title: "Hover cursor size", image: UIImage(systemName: "scope")) { [weak self] _ in
            guard let self else { return }
            studio.showSettings()
        }]
    }
    @objc private func hover(_ g: UIHoverGestureRecognizer) {
        switch g.state {
        case .began, .changed:
            let local = g.location(in: studio.canvas)
            position = studio.canvas.bounds.contains(local) ? g.location(in: studio.surface) : nil
        default: position = nil
        }
        refresh()
    }
    func refresh() {
        guard let position, studio.ready, studio.visible, studio.tool != .cursor else {
            ring.isHidden = true; return
        }
        let base = studio.cursorDiameter?(studio.tool) ?? 20
        let diameter = max(4, min(240, base * multiplier))
        ring.bounds.size = CGSize(width: diameter, height: diameter)
        ring.center = position
        ring.layer.cornerRadius = diameter / 2
        ring.layer.borderColor = studio.color.cgColor
        ring.isHidden = false
    }
}
