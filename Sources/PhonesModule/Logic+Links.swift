import Foundation

// Whether a connection to an app server is still alive, and by cable or Wi‑Fi. Ports of register.tsx's
// `macAddresses`, `cableInterfaces`, `serverLinks` and the `livePort` closure in `checkDevices`.
//
// A server keeps a dead connection for a while after the cable is pulled, and the cable's IPv4 address changes now
// and then: a connection counts only while the Mac still has the address it came in on.

/// The Mac's addresses but loopback, each with its interface; IPv6 link-local ones also by scope id, which is how
/// lsof names them (`fe80:<scope>::…`).
public struct MacAddresses: Sendable, Equatable {
    public var byAddress: [String: String]
    public var byScope: [Int: String]
    public init(byAddress: [String: String] = [:], byScope: [Int: String] = [:]) {
        self.byAddress = byAddress; self.byScope = byScope
    }
}

/// How devices reach an app server now.
public struct ServerLinks: Sendable, Equatable {
    public var cable: Bool
    public var wifi: Bool
    public init(cable: Bool, wifi: Bool) { self.cable = cable; self.wifi = wifi }
}

extension PhonesLogic {
    /// `macAddresses`: `ifconfig`.
    public nonisolated static func macAddresses(ifconfig: String) -> MacAddresses {
        var found = MacAddresses()
        var iface = ""
        for line in TextPattern.lines(ifconfig) {
            if let head = TextPattern.first(#"^([A-Za-z0-9_]+):"#, in: line)?[1] { iface = head }
            if let v4 = TextPattern.first(#"^\s+inet ([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)"#, in: line)?[1], !v4.hasPrefix("127.") {
                found.byAddress[v4] = iface
            }
            if let v6 = TextPattern.first(#"^\s+inet6 (fe80:[0-9a-f:]+)%[A-Za-z0-9_]+ .*scopeid 0x([0-9a-f]+)"#, in: line),
               let address = v6[1], let scope = v6[2].flatMap({ Int($0, radix: 16) }), iface != "lo0" {
                found.byAddress[address] = iface
                found.byScope[scope] = iface
            }
        }
        return found
    }

    /// `cableInterfaces`: `ioreg -w0 -t -r -c IONetworkInterface` → for each kind plugged in by USB, the Mac's network
    /// interfaces to it (an iPhone can show several; the address picks among them).
    public nonisolated static func cableInterfaces(ioregTree: String) -> [PhoneKind: [String]] {
        var found: [PhoneKind: [String]] = [:]
        var kind: PhoneKind?
        for line in TextPattern.lines(ioregTree) {
            if TextPattern.matches(#"\+-o Root\b"#, line) { kind = nil }
            if let device = TextPattern.first(#"\+-o (iPhone|iPad)@"#, in: line)?[1] { kind = device == "iPad" ? .iPad : .iPhone }
            if let iface = TextPattern.first(#"\+-o (en[0-9]+)\s+<class IOEthernetInterface"#, in: line)?[1], let kind {
                found[kind, default: []].append(iface)
            }
        }
        return found
    }

    /// `serverLinks`: `lsof -nP -iTCP -sTCP:ESTABLISHED` → whether a live connection to one of `ports` came in on a
    /// cable interface, or on any other (Wi‑Fi). A phone that reaches the Mac by its `.local` name often comes in on
    /// the Wi‑Fi's IPv6 link-local address. A connection on an interface in `ignoring` (another device's cable)
    /// counts as neither.
    public nonisolated static func serverLinks(
        established lsof: String, addresses: MacAddresses, cableInterfaces: Set<String>, ignoring: Set<String> = [],
        ports: Set<Int> = [8081]
    ) -> ServerLinks {
        var links = ServerLinks(cable: false, wifi: false)
        func count(_ iface: String?) {
            guard let iface else { return }
            if cableInterfaces.contains(iface) {
                links.cable = true
            } else if !ignoring.contains(iface) {
                links.wifi = true
            }
        }
        let v4 = #"TCP ([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+):([0-9]+)->[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+:[0-9]+ \(ESTABLISHED\)"#
        for m in TextPattern.all(v4, in: lsof) where m[2].flatMap({ Int($0) }).map(ports.contains) == true {
            count(addresses.byAddress[m[1] ?? ""])
        }
        let v6 = #"TCP \[fe80:([0-9a-f]+)::([0-9a-f:]+)\]:([0-9]+)->\[[^\]]+\]:[0-9]+ \(ESTABLISHED\)"#
        for m in TextPattern.all(v6, in: lsof) where m[3].flatMap({ Int($0) }).map(ports.contains) == true {
            guard let iface = m[1].flatMap({ Int($0, radix: 16) }).flatMap({ addresses.byScope[$0] }) else { continue }
            // Still the Mac's own address on that interface: else the connection is a dead one.
            if addresses.byAddress["fe80::\(m[2] ?? "")"] == iface { count(iface) }
        }
        return links
    }

    /// The `livePort` closure in `checkDevices`: the lowest port whose server lists the phone's app, while a connection
    /// to that port is still alive (any on Wi‑Fi, or on its own kind's cable while that kind is plugged in; another
    /// kind's cable counts for nothing, so an iPad's connection never vouches for an iPhone). Android is not
    /// checked for a live connection (adb reverse comes in on loopback), nor is anything when `established` could
    /// not be read. `targetsByPort` holds only the servers that answered. A phone that is off is live nowhere: else an
    /// unreachable second iPhone would read as live on the first one's app.
    public nonisolated static func livePort(
        of phone: Phone, targetsByPort: [Int: [MetroTarget]], known: [String: String], established: String?,
        addresses: MacAddresses, cableInterfaces: [PhoneKind: Set<String>], usb: Set<PhoneKind>
    ) -> Int? {
        guard phone.link != .off else { return nil }
        let own = cableInterfaces[phone.kind] ?? []
        let others = cableInterfaces.filter { $0.key != phone.kind }.values.reduce(into: Set<String>()) { $0.formUnion($1) }
            .subtracting(own)
        return targetsByPort.keys.sorted().first { port in
            guard isLive(phone, targets: targetsByPort[port] ?? [], known: known) else { return false }
            guard let established, phone.kind != .android else { return true }
            let links = serverLinks(
                established: established, addresses: addresses, cableInterfaces: own, ignoring: others, ports: [port]
            )
            return links.wifi || (usb.contains(phone.kind) && links.cable)
        }
    }
}
