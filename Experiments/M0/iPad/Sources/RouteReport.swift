import Foundation

struct RouteSummary: Encodable, Sendable {
    let status: String
    let usesWiFi: Bool
    let usesWiredEthernet: Bool
    let supportsIPv4: Bool
    let supportsIPv6: Bool
    let availableWiFiCount: Int
    let availableWiredEthernetCount: Int
}

struct RouteUpdates: Encodable {
    private(set) var updateCount = 0
    private(set) var everSatisfied = false
    private(set) var last: RouteSummary?

    mutating func observe(_ sample: RouteSummary) {
        updateCount += 1
        everSatisfied = everSatisfied || sample.status == "satisfied"
        last = sample
    }
}

struct RouteReport: Encodable {
    let schemaVersion = 1
    let runID = UUID()
    let sampleWindowSeconds = 5
    var complete = false
    var monitors = ["default": RouteUpdates(), "wifi": RouteUpdates(), "wiredEthernet": RouteUpdates()]
}
