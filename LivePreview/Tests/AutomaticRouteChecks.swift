import Foundation

@main
private enum AutomaticRouteChecks {
    static func main() throws {
        let run = UUID(), next = UUID()
        let now = ContinuousClock.now
        var failures = LiveRouteFailures()
        let order = [LiveSetupLane.bluetooth, .wifi, .cable].sorted { $0.priority < $1.priority }
        precondition(order == [.cable, .wifi, .bluetooth])
        let discovery = { (route: LiveMediaRoute?, allowed: Set<LiveSetupLane>) in
            allowed.filter { $0.shouldDiscover(whileHealthy: route) }
        }
        let all = Set(LiveSetupLane.allCases)
        precondition(discovery(.cable, all) == [.cable])
        precondition(discovery(.local, all) == [.cable, .wifi] && discovery(.nearby, all) == [.cable, .wifi])
        precondition(discovery(.bluetooth, all) == all && discovery(nil, all) == all)
        precondition(discovery(nil, [.cable, .wifi]) == [.cable, .wifi])
        precondition(discovery(.cable, [.wifi]) == [] && discovery(nil, [.wifi]) == [.wifi])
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
        let pendingUSB = LivePendingRouteOffer(run: run, path: .cable, issued: false, now: now)
        precondition(pendingUSB.decision(for: .local, in: run, now: now) == .wait)
        precondition(pendingUSB.decision(for: .cable, in: run, now: now) == .proceed)
        let pendingWiFi = LivePendingRouteOffer(run: run, path: .local, issued: false, now: now)
        precondition(pendingWiFi.decision(for: .cable, in: run, now: now) == .proceed)
        let issuedUSB = LivePendingRouteOffer(run: run, path: .cable, issued: true, now: now)
        precondition(issuedUSB.decision(for: .cable, in: run, now: now) == .reuse)
        precondition(issuedUSB.decision(for: .bluetooth, in: run, now: now) == .wait)
        precondition(issuedUSB.decision(for: .local, in: run, now: now.advanced(by: .seconds(31))) == .proceed)
        precondition(issuedUSB.decision(for: .local, in: next, now: now) == .proceed)
        let issuedWiFi = LivePendingRouteOffer(run: run, path: .local, issued: true, now: now)
        precondition(issuedWiFi.decision(for: .cable, in: run, now: now) == .wait)
        let usbFailed = LivePairRouteHint(lane: .wifi, session: nil, failedRun: run, failed: [.cable])
        precondition(issuedUSB.reportedFailed(by: usbFailed))
        precondition(!issuedWiFi.reportedFailed(by: usbFailed))
        let staleFailure = LivePairRouteHint(lane: .wifi, session: nil, failedRun: next, failed: [.cable])
        precondition(!issuedUSB.reportedFailed(by: staleFailure))
        let original = Data(#"{"askToShare":false}"#.utf8)
        let old = try JSONDecoder().decode(LivePairRequest.self, from: original)
        precondition(old.routeHint == nil)
        for lane in LiveSetupLane.allCases {
            precondition(old.received(on: lane).routeHint?.lane == lane)
        }
        let request = LivePairRequest(askToShare: false, stoppedRun: nil, routeHint: wifi)
        let actual = request.received(on: .cable).routeHint
        precondition(actual?.lane == .cable && actual?.failed == [.local] && actual?.session == run)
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
        print("PASS authenticated USB, local and nearby Wi-Fi, offline Bluetooth fallback, discovery restored on loss, cooldown expiry, concurrent offers, proof reservations, run isolation and legacy requests")
    }
}
