import PencilKit
import UIKit

/// Run with check-laser-picker.sh on a logged-in Mac. Only the local fixture window is used.
@main @MainActor final class LaserPickerApp: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: "Picker", sessionRole: session.role)
        configuration.delegateClass = LaserPickerScene.self
        return configuration
    }
}

@MainActor final class LaserPickerScene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        var book = StudioPaletteBook()
        book.choose(preset: 1)
        book.add(0x123456)
        precondition(book.saveAs("Workshop"))
        StudioPreference("inkPalette", default: StudioPaletteBook()).value = book
        let controller = LiveCanvasController(), window = UIWindow(windowScene: scene)
        self.window = window
        window.rootViewController = controller
        window.makeKeyAndVisible()
        Task { @MainActor in
            do {
                try await checkPicker(controller)
                print("PASS Laser VoiceOver action, anchored quick picker, custom palette and selection, shared native editor, toolbar and PencilKit")
                exit(0)
            } catch {
                print("FAIL \(error)")
                exit(1)
            }
        }
    }

    private func checkPicker(_ controller: LiveCanvasController) async throws {
        let studio = controller.studio!
        let display = LiveDisplayDescriptor(id: UUID(), documentID: UUID(), name: "Fixture", width: 1200, height: 800, rotation: 0)
        try controller.receiveControl(LiveDisplayControl.catalog([display]).encode())
        try controller.receiveControl(LiveDisplayControl.activate(display: display.id, epoch: UUID(), ink: .init(strokes: [])).encode())
        studio.canvas.isUserInteractionEnabled = true
        studio.setToolbarEdge(.bottom)
        studio.select(.laser)
        controller.view.layoutIfNeeded()
        let laser = studio.toolbar.button(for: .laser)!, inks = studio.feature(StudioInkPalettes.self)!
        try await waitFor("Laser button layout") { laser.window != nil && laser.bounds.width > 0 }
        let action = laser.accessibilityCustomActions!.first { $0.name == "Choose laser color" }!
        precondition(action.actionHandler?(action) == true)
        try await waitFor("Laser quick popover") { controller.presentedViewController?.view.window != nil }
        let quick = controller.presentedViewController!
        precondition(quick.popoverPresentationController?.sourceView === laser)
        func choices() -> [UIButton] {
            func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
            return descendants(quick.view).compactMap { $0 as? UIButton }.filter {
                $0.accessibilityIdentifier?.hasPrefix("studio.laserSwatch.") == true
            }.sorted { $0.accessibilityIdentifier! < $1.accessibilityIdentifier! }
        }
        try await waitFor("custom palette swatches") { choices().count == 6 }
        let swatches = choices(), toolbar = inks.toolbarButtons()
        for slot in toolbar.indices {
            precondition(swatches[slot].accessibilityValue == toolbar[slot].accessibilityValue)
            precondition(swatches[slot].bounds.width >= 44 && swatches[slot].bounds.height >= 44)
        }
        precondition(swatches[5].accessibilityTraits.contains(.selected) && CanvasInk.rgb(studio.color) == 0x123456)
        swatches[2].sendActions(for: .touchUpInside)
        try await waitFor("quick color to reach the toolbar") { choices().filter(\.isSelected).map(\.accessibilityIdentifier) == ["studio.laserSwatch.2"] && toolbar[2].isSelected }
        precondition(studio.tool == .laser && CanvasInk.rgb(studio.color) == 0x10DAEA)
        toolbar[3].sendActions(for: .touchUpInside)
        try await waitFor("toolbar color to reach the quick picker") { choices().filter(\.isSelected).map(\.accessibilityIdentifier) == ["studio.laserSwatch.3"] }
        inks.editLaserColor()
        try await waitFor("native color editor") { controller.presentedViewController is UIColorPickerViewController }
        let editor = controller.presentedViewController as! UIColorPickerViewController
        precondition(editor.popoverPresentationController?.sourceView === laser)
        precondition(CanvasInk.rgb(editor.selectedColor) == 0x9C54F6 && !editor.supportsAlpha)
        inks.colorPickerViewController(editor, didSelect: .black, continuously: false)
        precondition(CanvasInk.rgb(inks.swatch(3)) == 0 && toolbar[3].isSelected)
        studio.select(.pen)
        precondition(CanvasInk.rgb((studio.canvas.tool as! PKInkingTool).color) == 0)
    }

    private func waitFor(_ operation: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while !condition() {
            if ContinuousClock.now >= deadline { throw ProbeFailure("Timed out waiting for \(operation)") }
            try await Task.sleep(for: .milliseconds(25))
        }
    }
}

// The picker exercises production controls without starting hardware or network discovery.
struct LivePadRouteActivity {
    let run: UUID
    let route: LiveMediaRoute
    let live: Bool
}
@MainActor final class LivePadPairing {
    init(presenter: UIViewController, idle: @escaping () -> Bool, session: @escaping () -> LivePadRouteActivity?,
         status: @escaping (String) -> Void, revoked: @escaping () -> Void, receive: @escaping (UUID, ProbeInvitation) -> Void) {}
    func foreground() {}
    func background() {}
    func choose() {}
    func stopped(run: String?) {}
    func finishedOffer(run: String?) {}
    func mediaFailed(_ invitation: ProbeInvitation, run: String?) {}
    func refreshDiscovery() {}
    func setAutomatic(_ enabled: Bool, run: UUID) {}
}
