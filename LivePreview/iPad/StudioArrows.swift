import UIKit
@MainActor
final class StudioArrows: LiveStudioFeature {
    let tools: [LiveStudioTool] = [.line, .arrow, .temporaryArrow]
    init(studio: LiveStudioPad) {
        studio.shapes[.line] = .line
        studio.shapes[.arrow] = .arrow
        studio.shapes[.temporaryArrow] = .arrow
    }
}
