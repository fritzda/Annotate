import PencilKit
import UIKit

/// The synthetic target and ink share one unrotated coordinate space, including after a resize.
final class CalibrationSurface: UIView {
    let canvas = PKCanvasView()
    let movie = MovieBackdrop()
    private let card = OrientationCard(frame: CalibrationGeometry.card)

    init() {
        super.init(frame: .zero)
        addSubview(card)
        card.backgroundColor = .white
        movie.frame = card.bounds
        card.addSubview(movie)
        card.addSubview(canvas)
        canvas.frame = card.bounds
        canvas.contentSize = card.bounds.size
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.overrideUserInterfaceStyle = .light
        canvas.isScrollEnabled = false
        canvas.drawingPolicy = .anyInput
        canvas.accessibilityIdentifier = "calibrationCanvas"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let fitted = CalibrationGeometry.fittedFrame(in: bounds)
        guard !fitted.isEmpty else { return }
        let scale = fitted.width / card.bounds.width
        card.transform = CGAffineTransform(scaleX: scale, y: scale)
        card.center = CGPoint(x: fitted.midX, y: fitted.midY)
    }
}

private final class OrientationCard: UIView {
    override func draw(_ rect: CGRect) {
        let width = bounds.width
        let height = bounds.height
        UIColor.black.setStroke()
        UIBezierPath(rect: bounds.insetBy(dx: 1, dy: 1)).stroke()

        corner("TL", color: .systemRed, at: CGPoint(x: 0.1 * width, y: 0.1 * height), left: true)
        corner("TR", color: .systemGreen, at: CGPoint(x: 0.9 * width, y: 0.1 * height), left: false)
        corner("BL", color: .systemBlue, at: CGPoint(x: 0.1 * width, y: 0.9 * height), left: true)
        corner("BR", color: .systemYellow, at: CGPoint(x: 0.9 * width, y: 0.9 * height), left: false)

        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let arrow = UIBezierPath()
        arrow.move(to: CGPoint(x: center.x - 18, y: center.y))
        arrow.addLine(to: CGPoint(x: center.x + 18, y: center.y))
        arrow.move(to: CGPoint(x: center.x, y: center.y + 18))
        arrow.addLine(to: CGPoint(x: center.x, y: center.y - 44))
        arrow.addLine(to: CGPoint(x: center.x - 10, y: center.y - 31))
        arrow.move(to: CGPoint(x: center.x, y: center.y - 44))
        arrow.addLine(to: CGPoint(x: center.x + 10, y: center.y - 31))
        arrow.lineWidth = 3
        arrow.stroke()
    }

    private func corner(_ label: String, color: UIColor, at point: CGPoint, left: Bool) {
        color.setFill()
        let marker = UIBezierPath(ovalIn: CGRect(x: point.x - 14, y: point.y - 14, width: 28, height: 28))
        marker.fill()
        marker.stroke()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedSystemFont(ofSize: 24, weight: .semibold),
            .foregroundColor: UIColor.black
        ]
        let size = (label as NSString).size(withAttributes: attributes)
        let origin = CGPoint(x: left ? point.x + 24 : point.x - 24 - size.width,
                             y: point.y - size.height / 2)
        (label as NSString).draw(at: origin, withAttributes: attributes)
    }
}
