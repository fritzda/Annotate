import UIKit

@MainActor
final class StudioGuides: LiveStudioFeature {
    enum Pattern: String, Codable, CaseIterable { case none, grid, dots, lines }
    private let preference = StudioPreference("guidePattern", default: Pattern.none)
    private unowned let studio: LiveStudioPad
    private let layer = PatternView()
    init(studio: LiveStudioPad) {
        self.studio = studio
        let host = studio.surface.guides
        layer.isUserInteractionEnabled = false
        layer.backgroundColor = .clear
        layer.isOpaque = false
        layer.contentMode = .redraw
        layer.frame = host.bounds
        layer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.addSubview(layer)
        layer.pattern = preference.value
    }
    var pattern: Pattern {
        get { layer.pattern }
        set {
            preference.value = newValue
            layer.pattern = newValue
            studio.refresh()
        }
    }

    func items(in section: StudioMenuSection) -> [UIMenuElement] {
        guard section == .canvas || section == .settings else { return [] }
        let items = Pattern.allCases.map { pattern in
            UIAction(title: pattern.rawValue.capitalized, state: preference.value == pattern ? .on : .off) { [weak self] _ in
                self?.pattern = pattern
            }
        }
        return [UIMenu(title: "Guides", image: UIImage(systemName: "grid"), children: items)]
    }
    final class PatternView: UIView {
        var pattern = Pattern.none { didSet { setNeedsDisplay() } }
        override func draw(_ rect: CGRect) {
            guard pattern != .none, let c = UIGraphicsGetCurrentContext(), bounds.width > 0 else { return }
            let step = max(12, bounds.width / 32)
            let path = CGMutablePath()
            for y in stride(from: step, to: bounds.height, by: step) {
                if pattern == .dots {
                    for x in stride(from: step, to: bounds.width, by: step) {
                        path.addEllipse(in: CGRect(x: x - 1.3, y: y - 1.3, width: 2.6, height: 2.6))
                    }
                } else {
                    path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: bounds.width, y: y))
                }
            }
            if pattern == .grid {
                for x in stride(from: step, to: bounds.width, by: step) {
                    path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: bounds.height))
                }
            }
            c.addPath(path)
            c.setStrokeColor(UIColor.black.withAlphaComponent(0.44).cgColor)
            c.setLineWidth(pattern == .dots ? 1.7 : 2)
            c.strokePath()
            c.addPath(path)
            c.setStrokeColor(UIColor.white.withAlphaComponent(0.6).cgColor)
            c.setFillColor(UIColor.white.withAlphaComponent(0.6).cgColor)
            c.setLineWidth(0.8)
            c.drawPath(using: pattern == .dots ? .fill : .stroke)
        }
    }
}
