import Darwin
import Foundation
import Network
import SystemConfiguration

struct HostInterface {
    let address: IPv4Address
    let type: NWInterface.InterfaceType
    static let loopback = HostInterface(address: .loopback, type: .loopback)

    static func localWiFi() throws -> Self {
        let hardware = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
        let available = hardware.compactMap { interface -> HostInterface? in
            guard SCNetworkInterfaceGetInterfaceType(interface) == kSCNetworkInterfaceTypeIEEE80211,
                  let name = SCNetworkInterfaceGetBSDName(interface) as String? else { return nil }
            return try? localLAN(named: name)
        }
        guard available.count == 1, let wifi = available.first else {
            throw ProbeFailure("Choose Nearby Wi-Fi or connect the Mac to one local Wi-Fi network.")
        }
        return wifi
    }

    static func localLAN(named name: String) throws -> Self {
        let hardware = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
        guard let selected = hardware.first(where: { SCNetworkInterfaceGetBSDName($0) as String? == name }),
              let medium = SCNetworkInterfaceGetInterfaceType(selected) else {
            throw ProbeFailure("Unknown hardware interface.")
        }
        let type: NWInterface.InterfaceType
        if medium == kSCNetworkInterfaceTypeIEEE80211 { type = .wifi }
        else if medium == kSCNetworkInterfaceTypeEthernet { type = .wiredEthernet }
        else { throw ProbeFailure("Select a Wi-Fi or Ethernet interface.") }
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { throw ProbeFailure("Cannot inspect the selected interface.") }
        defer { freeifaddrs(first) }
        var addresses = Set<IPv4Address>()
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let info = entry.pointee
            guard String(cString: info.ifa_name) == name, (info.ifa_flags & UInt32(IFF_UP)) != 0,
                  let socketAddress = info.ifa_addr, socketAddress.pointee.sa_family == AF_INET else { continue }
            var raw = UnsafeRawPointer(socketAddress).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr
            if let address = withUnsafeBytes(of: &raw, { IPv4Address(Data($0)) }), ProbeInvitation.isPrivateLAN(address) {
                addresses.insert(address)
            }
        }
        guard addresses.count == 1, let address = addresses.first else {
            throw ProbeFailure("The interface needs one unambiguous private or link-local IPv4 address.")
        }
        return Self(address: address, type: type)
    }
}
