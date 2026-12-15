import Foundation

enum LiveToolbarEdge: String, CaseIterable, Codable {
    case top, right, bottom, left

    var title: String { rawValue.capitalized }
    var symbol: String { "rectangle." + rawValue + "third.inset.filled" }
    var horizontal: Bool { self == .top || self == .bottom }

    /// Coordinates for these two operations start in the upper left of the canvas.
    static func nearest(to point: CGPoint, in box: CGRect) -> Self {
        let distances: [(Self, CGFloat)] = [
            (.left, abs(point.x - box.minX)), (.right, abs(box.maxX - point.x)),
            (.top, abs(point.y - box.minY)), (.bottom, abs(box.maxY - point.y))
        ]
        return distances.min { $0.1 < $1.1 }!.0
    }

    func canvas(in box: CGRect, reserving inset: CGFloat) -> CGRect {
        let consumed = max(0, min(inset, horizontal ? box.height : box.width))
        var area = box
        if horizontal { area.size.height -= consumed } else { area.size.width -= consumed }
        if self == .left { area.origin.x += consumed }
        if self == .top { area.origin.y += consumed }
        return area
    }

    /// AppKit screen coordinates start at the lower left, including on secondary displays.
    func panelOrigin(size: CGSize, in visible: CGRect, margin: CGFloat = 8) -> CGPoint {
        let maxX = max(visible.minX, visible.maxX - size.width)
        let maxY = max(visible.minY, visible.maxY - size.height)
        var x = visible.midX - size.width / 2
        var y = visible.midY - size.height / 2
        switch self {
        case .left: x = visible.minX + margin
        case .right: x = maxX - margin
        case .top: y = maxY - margin
        case .bottom: y = visible.minY + margin
        }
        return CGPoint(x: min(max(x, visible.minX), maxX), y: min(max(y, visible.minY), maxY))
    }
}
