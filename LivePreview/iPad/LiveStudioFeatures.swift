import Foundation

@MainActor
enum LiveStudioFeatures {
    static let types: [any LiveStudioFeature.Type] = [StudioAppearance.self]
}
