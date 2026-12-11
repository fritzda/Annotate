import AppKit
@MainActor
final class StudioMacClear: LiveStudioMacFeature {
    private unowned let studio: LiveStudioMac
    init(studio: LiveStudioMac) { self.studio = studio }
    func receive(_ command: LiveStudioCommand) -> Bool {
        guard command.kind == "studio.clear", let all = command.flag else { return false }
        studio.host.clearAuthorizedDrawings(all: all)
        return true
    }
}
