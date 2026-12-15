import Foundation

@main
private enum AutomaticRouteChecks {
    static func main() throws {
        let run = UUID(), next = UUID()
        let now = ContinuousClock.now
        var failures = LiveRouteFailures()
        let order = [LiveSetupLane.bluetooth, .wifi, .cable].sorted { $0.priority < $1.priority }
        precondition(order == [.cable, .wifi, .bluetooth])
        let usb = LivePairRouteHint(lane: .cable, session: nil, failedRun: nil, failed: [])
        precondition(usb.choices(for: run, suppressed: [], cableAvailable: true) == [.cable])
        precondition(usb.choices(for: run, suppressed: [], cableAvailable: false).isEmpty)
        let wifi = LivePairRouteHint(lane: .wifi, session: run, failedRun: run, failed: [.local])
        precondition(wifi.choices(for: run, suppressed: [], cableAvailable: true) == [.nearby])
        precondition(wifi.choices(for: next, suppressed: [], cableAvailable: true) == [.local,.nearby])
        failures.record(.nearby, run: run, now: now)
        precondition(wifi.choices(for: run, suppressed: failures.suppressed(for: run, now: now), cableAvailable: true).isEmpty)
        precondition(failures.suppressed(for: run, now: now.advanced(by: .seconds(21))).isEmpty)
        let radio = LivePairRouteHint(lane: .bluetooth, session: nil, failedRun: nil, failed: [])
        precondition(radio.choices(for: run, suppressed: [.local,.nearby], cableAvailable: false) == [.bluetooth])
        failures.record(.bluetooth, run: run, now: now)
        precondition(failures.suppressed(for: run, now: now.advanced(by: .seconds(30))) == [.bluetooth])
        precondition(failures.suppressed(for: next, now: now).isEmpty)
        let original = Data(#"{"askToShare":false}"#.utf8)
        let old = try JSONDecoder().decode(LivePairRequest.self, from: original)
        precondition(old.routeHint == nil)
        let request = LivePairRequest(askToShare: false, stoppedRun: nil, routeHint: wifi)
        let bytes = try JSONEncoder().encode(request)
        let decoded = try JSONDecoder().decode(LivePairRequest.self, from: bytes)
        precondition(decoded.routeHint?.session == run && decoded.routeHint?.failed == [.local])
        let unavailable = LivePairOffer(runID: run, invitation: nil, automatic: true, unavailableLane: .wifi)
        let reply = try JSONDecoder().decode(LivePairOffer.self, from: JSONEncoder().encode(unavailable))
        precondition(reply.unavailableLane == .wifi && reply.invitation == nil)
        let proposal = UUID()
        let rejection = try LiveRouteHandoff.declined(proposal)
        precondition(LiveRouteHandoff.declinedProposal(rejection) == proposal && LiveRouteHandoff.policy(in: rejection) == nil)
        let policy = try LiveRouteHandoff.policy(for: run, automatic: false)
        precondition(LiveRouteHandoff.policy(in: policy)?.run == run && LiveRouteHandoff.policy(in: policy)?.automatic == false)
        print("PASS authenticated USB, local and nearby Wi-Fi, offline Bluetooth fallback, cooldown expiry, run isolation and legacy requests")
    }
}
