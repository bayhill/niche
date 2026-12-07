import Darwin
import Foundation

/// One IPv4 address of this Mac's network interfaces, as `getifaddrs` lists it.
struct InterfaceAddress: Sendable, Equatable {
    /// "en0", "lo0", "utun3"
    var interface: String
    /// "192.168.1.24"
    var address: String
    var isUp: Bool
    var isLoopback: Bool
}

/// The addresses a phone on the same Wi-Fi or Ethernet can reach this Mac at.
enum LANAddresses {
    /// The usable ones, by interface number (`en0`, `en2`, `en10`): up, not loopback, not self-assigned (169.254), and on a Wi-Fi or Ethernet
    /// interface (`en…`). VPN tunnels and bridges for virtual machines are left out: a phone can't reach them.
    static func pick(_ all: [InterfaceAddress]) -> [String] {
        all.enumerated()
            .filter { _, entry in
                entry.isUp && !entry.isLoopback && entry.interface.hasPrefix("en") && !entry.address.hasPrefix("169.254.")
            }
            .sorted { (number($0.element.interface), $0.offset) < (number($1.element.interface), $1.offset) }
            .map(\.element.address)
    }

    /// The number after `en`; as text "en10" would come before "en2".
    private static func number(_ interface: String) -> Int {
        Int(interface.dropFirst(2)) ?? .max
    }

    /// This Mac's addresses now. Reads the interface list only; sends nothing.
    static func current() -> [String] { pick(interfaces()) }

    private static func interfaces() -> [InterfaceAddress] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return [] }
        defer { freeifaddrs(first) }
        var found: [InterfaceAddress] = []
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let socketAddress = entry.ifa_addr, socketAddress.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let status = getnameinfo(
                socketAddress, socklen_t(socketAddress.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST
            )
            guard status == 0 else { continue }
            let flags = Int32(entry.ifa_flags)
            found.append(InterfaceAddress(
                interface: String(cString: entry.ifa_name),
                address: String(decoding: host.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self),
                isUp: flags & IFF_UP != 0 && flags & IFF_RUNNING != 0,
                isLoopback: flags & IFF_LOOPBACK != 0
            ))
        }
        return found
    }
}

extension DevServer {
    /// The address a phone on the same network opens it at, `http://192.168.1.24:5173`; `nil` when only this Mac
    /// can reach it or this Mac has no LAN address it listens on.
    /// - Parameter lanAddresses: this Mac's LAN addresses (`LANAddresses.current()`), the preferred one first.
    func networkURL(lanAddresses: [String]) -> URL? {
        let host: String?
        switch reach {
        case .loopback: host = nil
        case .allInterfaces: host = lanAddresses.first
        // Bound to one address: only that one reaches it, and only if it is on the LAN.
        case .address: host = hosts.first { lanAddresses.contains($0) }
        }
        return host.flatMap { URL(string: "http://\($0):\(port)") }
    }
}
