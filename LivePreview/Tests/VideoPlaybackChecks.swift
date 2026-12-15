import Foundation

@main
private enum VideoPlaybackChecks {
    static func main() throws {
        let epoch = UUID()
        var pad = LiveVideoPlayback()
        precondition(pad.mayDecode && pad.requestToggle() == nil)
        let capability = LiveVideoControl(kind: .state, epoch: epoch, mode: .live)
        let bytes = try JSONEncoder().encode(capability)
        precondition(LiveVideoControl.read(bytes, epoch: UUID()) == nil)
        precondition(LiveVideoControl.read(bytes, epoch: epoch) == capability)
        pad.accept(.live)
        precondition(pad.requestToggle() == .frozen && !pad.mayDecode)
        pad.fenceDisplay()
        precondition(pad.wantsFrozen && !pad.mayDecode)
        pad.accept(.live)
        precondition(!pad.mayDecode && pad.requestToggle() == nil)
        pad.accept(.frozen)
        precondition(pad.phase == .frozen && !pad.mayDecode)
        pad.fenceDisplay()
        precondition(pad.wantsFrozen && !pad.mayToggle)
        pad.accept(.frozen)
        precondition(pad.mayToggle && !pad.mayDecode)
        precondition(pad.requestToggle() == .live && !pad.mayDecode)
        pad.accept(.live)
        precondition(pad.mayDecode && pad.phase == .waitingForFreshFrame)
        pad.didPresent()
        precondition(pad.phase == .live)
        pad = LiveVideoPlayback()
        pad.accept(.frozen)
        precondition(pad.phase == .frozen && pad.requestToggle() == .live)
        pad = LiveVideoPlayback()
        precondition(!pad.wantsFrozen && pad.mayDecode)
        print("PASS legacy live playback, scoped freeze, handoff/loss during a pending or confirmed freeze, and fresh-frame resume")
    }
}
