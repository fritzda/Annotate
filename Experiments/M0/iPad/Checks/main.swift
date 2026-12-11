import CoreGraphics
import Foundation

// Host-side checks use the same fitted frame and top-left coordinates as the iPad.
func close(_ value: CGFloat, to expected: CGFloat) -> Bool {
    abs(value - expected) < 0.000_001
}

let cases: [(viewport: CGRect, expected: CGRect)] = [
    (CGRect(x: 0, y: 0, width: 1024, height: 768), CGRect(x: 0, y: 96, width: 1024, height: 576)),
    (CGRect(x: 24, y: 60, width: 720, height: 960), CGRect(x: 24, y: 337.5, width: 720, height: 405)),
    (CGRect(x: 8, y: 16, width: 1400, height: 540), CGRect(x: 228, y: 16, width: 960, height: 540))
]

for (viewport, expected) in cases {
    let fitted = CalibrationGeometry.fittedFrame(in: viewport)
    precondition(fitted == expected, "Wrong aperture for \(viewport)")
    let units: [CGFloat] = [0, 0.1, 0.5, 0.9, 1]
    for x in units {
        for y in units {
            let point = CGPoint(x: fitted.minX + fitted.width * x, y: fitted.minY + fitted.height * y)
            guard let result = CalibrationGeometry.normalized(point, in: fitted) else {
                fatalError("Card point rejected")
            }
            precondition(close(result.x, to: x) && close(result.y, to: y), "Wrong normalized point")
        }
    }
    for point in [CGPoint(x: fitted.minX - 1, y: fitted.midY), CGPoint(x: fitted.maxX + 1, y: fitted.midY),
                  CGPoint(x: fitted.midX, y: fitted.minY - 1), CGPoint(x: fitted.midX, y: fitted.maxY + 1)] {
        precondition(CalibrationGeometry.normalized(point, in: fitted) == nil, "Off-card point accepted")
    }
}

precondition(CalibrationGeometry.fittedFrame(in: .zero).isEmpty)
precondition(CalibrationGeometry.normalized(.zero, in: .zero) == nil)
print("Passed 3 aspect fits, 75 in-card positions, 12 outside positions and 2 empty-frame checks.")

precondition(ObservationFile(pickerBranch: "custom18") == nil, "Run host checks without the device observation flag")
var observed = ProbeObservation(pickerBranch: "custom18")
observed.observe(pickerVisible: true, movieReady: false, input: .pencil, strokeCount: 1)
observed.observe(pickerVisible: true, movieReady: true, input: .finger, strokeCount: 2)
observed.observe(pickerVisible: false, movieReady: false, input: .pencil, strokeCount: 1)
precondition(observed.pickerEverVisible && observed.movieEverReadyForDisplay)
precondition(!observed.pickerVisible && !observed.movieReadyForDisplay)
precondition(observed.inputKindsObserved == [.pencil, .finger] && observed.maximumStrokeCount == 2)
let previouslyObserved = observed
observed.observe(pickerVisible: false, movieReady: false, input: .pencil, strokeCount: 1)
precondition(observed == previouslyObserved, "A repeated contact would trigger another write")
let keys = ["schemaVersion", "startedAt", "pickerBranch", "pickerVisible", "pickerEverVisible",
            "movieReadyForDisplay", "movieEverReadyForDisplay", "inputKindsObserved", "maximumStrokeCount"]
let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(observed)) as? [String: Any]
precondition(object.map { Set($0.keys) == Set(keys) } == true, "Observation schema changed")
print("Passed observation opt-in, cumulative state, duplicate suppression and JSON field checks.")

var routes = RouteReport()
precondition(routes.runID != RouteReport().runID && !routes.complete && routes.sampleWindowSeconds == 5)
let wifi = RouteSummary(status: "satisfied", usesWiFi: true, usesWiredEthernet: false,
                        supportsIPv4: true, supportsIPv6: true, availableWiFiCount: 1, availableWiredEthernetCount: 0)
routes.monitors["wifi"]?.observe(wifi)
routes.complete = true
let routeObject = try JSONSerialization.jsonObject(with: JSONEncoder().encode(routes)) as! [String: Any]
precondition(Set(routeObject.keys) == ["schemaVersion", "runID", "sampleWindowSeconds", "complete", "monitors"])
let monitors = routeObject["monitors"] as! [String: [String: Any]]
precondition(Set(monitors.keys) == ["default", "wifi", "wiredEthernet"])
precondition(monitors["wiredEthernet"]?["updateCount"] as? Int == 0 && monitors["wiredEthernet"]?["last"] == nil)
precondition(monitors["wifi"]?["everSatisfied"] as? Bool == true && monitors["wifi"]?["updateCount"] as? Int == 1)
let latest = monitors["wifi"]?["last"] as! [String: Any]
precondition(Set(latest.keys) == ["status", "usesWiFi", "usesWiredEthernet", "supportsIPv4", "supportsIPv6",
                                  "availableWiFiCount", "availableWiredEthernetCount"])
print("Passed route run freshness, aggregate updates, missing-callback handling and JSON field checks.")
