import CoreGraphics

enum CalibrationGeometry {
    static let card = CGRect(x: 0, y: 0, width: 960, height: 540)

    static func fittedFrame(in viewport: CGRect) -> CGRect {
        guard viewport.width > 0, viewport.height > 0 else { return .zero }
        let scale = min(viewport.width / card.width, viewport.height / card.height)
        let width = card.width * scale
        let height = card.height * scale
        return CGRect(x: viewport.midX - width / 2, y: viewport.midY - height / 2,
                      width: width, height: height)
    }

    static func normalized(_ point: CGPoint, in frame: CGRect) -> CGPoint? {
        guard frame.width > 0, frame.height > 0,
              point.x >= frame.minX, point.x <= frame.maxX,
              point.y >= frame.minY, point.y <= frame.maxY else { return nil }
        return CGPoint(x: (point.x - frame.minX) / frame.width,
                       y: (point.y - frame.minY) / frame.height)
    }
}
