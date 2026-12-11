import Network
import UIKit

final class RouteProbeViewController: UIViewController {
    private let status = UILabel()
    private var report = RouteReport()
    private var monitors: [NWPathMonitor] = []
    private var destination: URL?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        status.font = .preferredFont(forTextStyle: .body)
        status.textAlignment = .center
        status.numberOfLines = 0
        status.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(status)
        NSLayoutConstraint.activate([
            status.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
            status.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            status.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16)
        ])
        start()
    }

    private func start() {
        do {
            let documents = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
                                                        appropriateFor: nil, create: true)
            let url = documents.appendingPathComponent("m0-routes.json")
            try JSONEncoder().encode(report).write(to: url, options: .atomic)
            destination = url
        } catch {
            status.text = "Could not start the route observation."
            return
        }

        status.text = "Observing local routes for five seconds…"
        let queue = DispatchQueue(label: "m0.passive.routes")
        let paths: [(String, NWPathMonitor)] = [
            ("default", NWPathMonitor()),
            ("wifi", NWPathMonitor(requiredInterfaceType: .wifi)),
            ("wiredEthernet", NWPathMonitor(requiredInterfaceType: .wiredEthernet))
        ]
        for (name, monitor) in paths {
            monitor.pathUpdateHandler = { [weak self] path in
                let summary = Self.summarize(path)
                DispatchQueue.main.async { [weak self] in
                    guard let self, !report.complete else { return }
                    report.monitors[name]?.observe(summary)
                }
            }
            monitors.append(monitor)
            monitor.start(queue: queue)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(report.sampleWindowSeconds)) { [weak self] in
            self?.finish()
        }
    }

    private nonisolated static func summarize(_ path: NWPath) -> RouteSummary {
        let status: String
        switch path.status {
        case .satisfied: status = "satisfied"
        case .unsatisfied: status = "unsatisfied"
        case .requiresConnection: status = "requiresConnection"
        @unknown default: status = "unknown"
        }
        let interfaces = path.availableInterfaces
        return RouteSummary(status: status, usesWiFi: path.usesInterfaceType(.wifi),
                            usesWiredEthernet: path.usesInterfaceType(.wiredEthernet),
                            supportsIPv4: path.supportsIPv4, supportsIPv6: path.supportsIPv6,
                            availableWiFiCount: interfaces.filter { $0.type == .wifi }.count,
                            availableWiredEthernetCount: interfaces.filter { $0.type == .wiredEthernet }.count)
    }

    private func finish() {
        report.complete = true
        monitors.forEach { $0.cancel() }
        monitors.removeAll()
        guard let destination else { return }
        do {
            try JSONEncoder().encode(report).write(to: destination, options: .atomic)
            let wifi = report.monitors["wifi"]?.last?.status ?? "no update"
            let wired = report.monitors["wiredEthernet"]?.last?.status ?? "no update"
            status.text = "Route check complete\nWi-Fi \(wifi)\nWired Ethernet \(wired)"
        } catch {
            status.text = "Could not save the completed route observation."
        }
    }
}
