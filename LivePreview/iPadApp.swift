import SwiftUI

@main
struct LivePadApp: App {
    init() { LivePadStartup.mark(.appStarted) }

    var body: some Scene {
        WindowGroup {
            LiveCanvas().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct LiveCanvas: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> LiveCanvasController {
        LivePadStartup.mark(.sceneCreated)
        return LiveCanvasController()
    }
    func updateUIViewController(_ controller: LiveCanvasController, context: Context) {}
}

// UIKit may restore a previously connected session using the delegate saved by the first build.
@MainActor
final class LivePadScene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        LivePadStartup.mark(.restoredScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = LiveCanvasController()
        self.window = window
        window.makeKeyAndVisible()
    }
}
