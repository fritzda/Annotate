import UIKit
@MainActor
final class StudioShapes: LiveStudioFeature {
    let tools: [LiveStudioTool] = [.rectangle, .filledRectangle, .ellipse, .filledEllipse]
    init(studio: LiveStudioPad) {
        studio.shapes[.rectangle] = .rectangle
        studio.shapes[.filledRectangle] = .filledRectangle
        studio.shapes[.ellipse] = .ellipse
        studio.shapes[.filledEllipse] = .filledEllipse
    }
}
