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
    func items(in section: StudioMenuSection) -> [UIMenuElement] {
        guard section == .settings else { return [] }
        return [UIAction(title: "Hover cursor size", image: UIImage(systemName: "scope")) { [weak self] _ in
            guard let self else { return }
            studio.present(StudioControlSheet("Hover cursor") {
                StudioValueSlider("Size", value: size.value, in: 0.5...3, step: 0.1,
                                  format: { String(format: "%.1f×", $0) }) { [weak self] newValue in
                    self?.size.value = newValue
                    self?.refresh()
                }
            })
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
        let diameter = max(4, min(240, base * size.value))
        ring.bounds.size = CGSize(width: diameter, height: diameter)
        ring.center = position
        ring.layer.cornerRadius = diameter / 2
        ring.layer.borderColor = studio.color.cgColor
        ring.isHidden = false
    }
}
