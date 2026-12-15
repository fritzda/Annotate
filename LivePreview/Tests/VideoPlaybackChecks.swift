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
        pad.accept(.live)
        precondition(!pad.mayDecode && pad.requestToggle() == nil)
        pad.accept(.frozen)
        precondition(pad.phase == .frozen && !pad.mayDecode)
        precondition(pad.requestToggle() == .live && !pad.mayDecode)
        pad.accept(.live)
        precondition(pad.mayDecode && pad.phase == .waitingForFreshFrame)
        pad.didPresent()
        precondition(pad.phase == .live)
        pad = LiveVideoPlayback()
        pad.accept(.frozen)
        precondition(pad.phase == .unavailable && pad.requestToggle() == nil)
        print("PASS legacy live playback, scoped capability, freeze, draining old pictures and fresh-frame resume")
    }
}
