import UIKit

enum LiveStudioTool: String, CaseIterable, Codable {
    case pen, marker, eraser, cursor, laser
    case rectangle, filledRectangle, ellipse, filledEllipse, line, arrow, temporaryArrow

    var title: String {
        switch self {
        case .pen: "Pen"
        case .marker: "Highlighter"
        case .eraser: "Eraser"
        case .cursor: "Mac cursor"
        case .laser: "Laser pointer"
        case .rectangle: "Rectangle"
        case .filledRectangle: "Filled rectangle"
        case .ellipse: "Ellipse"
        case .filledEllipse: "Filled ellipse"
        case .line: "Line"
        case .arrow: "Arrow"
        case .temporaryArrow: "Temporary arrow"
        }
    }

    var symbol: String {
        switch self {
        case .pen: "pencil.tip"
        case .marker: "highlighter"
        case .eraser: "eraser"
        case .cursor: "cursorarrow"
        case .laser: "scope"
        case .rectangle: "rectangle"
        case .filledRectangle: "rectangle.fill"
        case .ellipse: "circle"
        case .filledEllipse: "circle.fill"
        case .line: "line.diagonal"
        case .arrow: "arrow.up.right"
        case .temporaryArrow: "arrow.up.right.circle.dotted"
        }
    }

    var isPencilKit: Bool { self == .pen || self == .marker || self == .eraser }

    var hasStrokeWidth: Bool {
        switch self {
        case .filledRectangle, .filledEllipse, .eraser, .cursor, .laser: false
        default: true
        }
    }
}

@MainActor
protocol LiveStudioFeature: AnyObject {
    init(studio: LiveStudioPad)
    var tools: [LiveStudioTool] { get }
    func toolbarButtons() -> [UIButton]
    func refresh()
    func receive(_ command: LiveStudioCommand) -> Bool
}

extension LiveStudioFeature {
    var tools: [LiveStudioTool] { [] }
    func toolbarButtons() -> [UIButton] { [] }
    func refresh() {}
    func receive(_ command: LiveStudioCommand) -> Bool { false }
}
