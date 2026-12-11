import AppKit

@MainActor
final class StudioMacVisibility: LiveStudioMacFeature {
    private unowned let studio: LiveStudioMac
    init(studio: LiveStudioMac) { self.studio = studio }
    func receive(_ command: LiveStudioCommand) -> Bool {
        guard command.kind == "studio.visible", let visible = command.flag else { return false }
        studio.host.activeOverlay?.setVisible(visible)
        return true
    }
}
