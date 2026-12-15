import Foundation

@MainActor
enum LiveStudioFeatures {
    static let types: [any LiveStudioFeature.Type] = [
        StudioEditHistory.self, StudioInkPalettes.self, StudioTrackpad.self, StudioShapes.self, StudioArrows.self,
        StudioAnnotationVisibility.self, StudioClearDrawings.self, StudioDrawingLibrary.self,
        StudioMarkupStyles.self, StudioHover.self, StudioAppearance.self, StudioCanvasSource.self,
        StudioCanvasColor.self, StudioToolbarPalette.self, StudioGuides.self, StudioCapture.self
    ]
}
