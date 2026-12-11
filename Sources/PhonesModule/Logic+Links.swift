import Foundation

// Whether a connection to an app server is still alive, and by cable or Wi‑Fi. Ports of register.tsx's
// `macAddresses`, `cableInterfaces`, `serverLinks` and the `livePort` closure in `checkDevices`.
//
// A server keeps a dead connection for a while after the cable is pulled, and the cable's IPv4 address changes now
// and then: a connection counts only while the Mac still has the address it came in on.

/// The Mac's addresses but loopback, each with its interface; IPv6 link-local ones also by scope id, which is how
/// lsof names them (`fe80:<scope>::…`). Other IPv6 addresses (global, unique local, temporary) are kept in their
/// canonical form (`PhonesLogic.canonicalIPv6`).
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
            } else if let v6 = TextPattern.first(#"^\s+inet6 ([0-9A-Fa-f:]+)\s"#, in: line)?[1], iface != "lo0",
                      !v6.lowercased().hasPrefix("fe80:"), let address = canonicalIPv6(v6) {
                found.byAddress[address] = iface
            }
        }
        return found
    }

    /// An IPv6 address as `inet_ntop` writes it (lowercase, zeros compressed), or `nil` for anything else, so
    /// ifconfig's and lsof's spellings of one address meet.
    nonisolated static func canonicalIPv6(_ text: String) -> String? {
        var address = in6_addr()
        guard inet_pton(AF_INET6, text, &address) == 1 else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(AF_INET6, &address, &buffer, socklen_t(buffer.count)) != nil else { return nil }
        return buffer.withUnsafeBufferPointer { $0.baseAddress.map { String(cString: $0) } }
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

    /// `ioreg -w0 -t -r -c IONetworkInterface` and `ioreg -p IOUSB -l -w0` → the iPhone or iPad behind each of the
    /// Mac's cable interfaces, by its UDID as `udidKey` writes it. The tree names the device above each interface by
    /// its registry id; the USB listing gives that id's serial number, which is the UDID without its dash. An
    /// interface whose device can't be found is left out: it is then told by its kind alone, as before.
    public nonisolated static func cableOwners(ioregTree: String, usb: String) -> [String: String] {
        var serials: [String: String] = [:]
        var device: String?
        for line in TextPattern.lines(usb) {
            if TextPattern.matches(#"\+-o "#, line) {
                device = TextPattern.first(#"\+-o (?:iPhone|iPad)@[^<]*<class [^,>]+, id (0x[0-9a-f]+)"#, in: line)?[1]
            } else if let device, let serial = TextPattern.first(#""USB Serial Number" = "([0-9A-Fa-f]+)""#, in: line)?[1] {
                serials[device] = udidKey(serial)
            }
        }
        var owners: [String: String] = [:]
        var owner: String?
        for line in TextPattern.lines(ioregTree) {
            if TextPattern.matches(#"\+-o Root\b"#, line) { owner = nil }
            if let id = TextPattern.first(#"\+-o (?:iPhone|iPad)@[^<]*<class [^,>]+, id (0x[0-9a-f]+)"#, in: line)?[1] {
                owner = serials[id]
            }
            if let iface = TextPattern.first(#"\+-o (en[0-9]+)\s+<class IOEthernetInterface"#, in: line)?[1], let owner {
                owners[iface] = owner
            }
        }
        return owners
    }

    /// `devicectl list devices -q --json-output /dev/stdout` → each device's name on the local network, by `udidKey`:
    /// the first of its `potentialHostnames` that is not just its UDID or a UUID, without devicectl's ".coredevice".
    public nonisolated static func appleHostnames(devicectlJSON: Data) -> [String: String] {
        struct List: Decodable {
            struct Result: Decodable { var devices: [Device] }
            struct Device: Decodable {
                struct Hardware: Decodable { var udid: String? }
                struct Connection: Decodable { var potentialHostnames: [String]? }
                var hardwareProperties: Hardware?
                var connectionProperties: Connection?
            }
            var result: Result
        }
        guard let list = try? JSONDecoder().decode(List.self, from: devicectlJSON) else { return [:] }
        var names: [String: String] = [:]
        for device in list.result.devices {
            guard let udid = device.hardwareProperties?.udid else { continue }
            let name = (device.connectionProperties?.potentialHostnames ?? []).lazy.compactMap { host -> String? in
                guard host.hasSuffix(".coredevice.local") else { return nil }
                let label = String(host.dropLast(".coredevice.local".count))
                guard udidKey(label) != udidKey(udid), !TextPattern.matches(#"^[0-9A-Fa-f]{8}-[0-9A-Fa-f-]{27}$"#, label),
                      TextPattern.matches(#"^[A-Za-z0-9-]+$"#, label) else { return nil }
                return "\(label).local"
            }.first
            if let name { names[udidKey(udid)] = name }
        }
        return names
    }

    /// `dscacheutil -q host -a name <host>` → the addresses it answered with, as `hostKey` writes them.
    public nonisolated static func hostAddresses(dscacheutil: String) -> Set<String> {
        Set(TextPattern.all(#"(?m)^ip(?:v6)?_address: (\S+)$"#, in: dscacheutil).compactMap { $0[1].map(hostKey) })
    }

    /// A connection's far end ("10.10.100.97:54176", "[fe80:1d::98:39a2:95fc:785c]:54167") → its address, as
    /// `hostKey` writes it.
    nonisolated static func peerHost(_ peer: String) -> String {
        if peer.hasPrefix("["), let close = peer.firstIndex(of: "]") {
            return hostKey(String(peer[peer.index(after: peer.startIndex)..<close]))
        }
        return hostKey(peer.lastIndex(of: ":").map { String(peer[..<$0]) } ?? peer)
    }

    /// One way of writing an address, whoever wrote it: lowercase, a link-local one without its scope (lsof and
    /// dscacheutil write "fe80:1d::…", others "fe80::…%en0"), an IPv6 one in its shortest form.
    nonisolated static func hostKey(_ address: String) -> String {
        var host = address.lowercased()
        if let percent = host.firstIndex(of: "%") { host = String(host[..<percent]) }
        if let m = TextPattern.first(#"^fe80:[0-9a-f]+::(.+)$"#, in: host), let rest = m[1] { host = "fe80::\(rest)" }
        if host.contains(":") { return canonicalIPv6(host) ?? host }
        return host
    }

    /// Each address the phones answered to on the local network → the phone's `udidKey`. An address two phones
    /// answered to is left out: it can't tell them apart.
    public nonisolated static func wifiOwners(_ addresses: [String: Set<String>]) -> [String: String] {
        var owners: [String: String] = [:]
        var both = Set<String>()
        for (udid, hosts) in addresses {
            for host in hosts {
                if let other = owners[host], other != udid { both.insert(host) } else { owners[host] = udid }
            }
        }
        return owners.filter { !both.contains($0.key) }
    }

    /// A UDID as both devicectl ("00008120-000C6C6A1162601E") and USB ("00008120000C6C6A1162601E") write it.
    public nonisolated static func udidKey(_ udid: String) -> String {
        udid.replacingOccurrences(of: "-", with: "").uppercased()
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
        for iface in connectionInterfaces(established: lsof, addresses: addresses, ports: ports) {
            if cableInterfaces.contains(iface) {
                links.cable = true
            } else if !ignoring.contains(iface) {
                links.wifi = true
            }
        }
        return links
    }

    /// The Mac's interface of every live connection to one of `ports`, one entry per connection. A connection whose
    /// Mac-side address the Mac no longer has (a cable pulled: its interface is gone, yet the server keeps the socket
    /// for minutes) is left out, as is loopback.
    nonisolated static func connectionInterfaces(established lsof: String, addresses: MacAddresses, ports: Set<Int>) -> [String] {
        liveConnections(established: lsof, addresses: addresses, ports: ports).map(\.interface)
    }

    /// Every live connection to one of `ports`: the Mac's interface it came in on, and the far end's address and port,
    /// which names that one connection. Dead ones and loopback left out, as `connectionInterfaces` says.
    nonisolated static func liveConnections(
        established lsof: String, addresses: MacAddresses, ports: Set<Int>
    ) -> [(interface: String, peer: String)] {
        var found: [(interface: String, peer: String)] = []
        let v4 = #"TCP ([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+):([0-9]+)->([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+:[0-9]+) \(ESTABLISHED\)"#
        for m in TextPattern.all(v4, in: lsof) where m[2].flatMap({ Int($0) }).map(ports.contains) == true {
            if let iface = addresses.byAddress[m[1] ?? ""] { found.append((iface, m[3] ?? "")) }
        }
        let v6 = #"TCP \[fe80:([0-9a-f]+)::([0-9a-f:]+)\]:([0-9]+)->(\[[^\]]+\]:[0-9]+) \(ESTABLISHED\)"#
        for m in TextPattern.all(v6, in: lsof) where m[3].flatMap({ Int($0) }).map(ports.contains) == true {
            guard let iface = m[1].flatMap({ Int($0, radix: 16) }).flatMap({ addresses.byScope[$0] }) else { continue }
            // Still the Mac's own address on that interface: else the connection is a dead one.
            if addresses.byAddress["fe80::\(m[2] ?? "")"] == iface { found.append((iface, m[4] ?? "")) }
        }
        // Any other IPv6 address of the Mac's (a phone on a network with global or unique local addresses).
        let global = #"TCP \[([0-9a-f:]+)\]:([0-9]+)->(\[[^\]]+\]:[0-9]+) \(ESTABLISHED\)"#
        for m in TextPattern.all(global, in: lsof) where m[2].flatMap({ Int($0) }).map(ports.contains) == true {
            guard let address = m[1], !address.hasPrefix("fe80:"), let canonical = canonicalIPv6(address) else { continue }
            if let iface = addresses.byAddress[canonical] { found.append((iface, m[3] ?? "")) }
        }
        return found
    }

    /// The live connections the phone's app holds to the server on `port`, each named by its far end, or `nil` when
    /// that can't be told.
    ///
    /// A React Native debug app keeps two connections that reconnect by themselves (the debugger's and the dev
    /// server's messages) and one for Fast Refresh, which its code opens once and never again. After the server
    /// restarts, the cable is pulled, or a phone on Wi‑Fi sleeps, every one of them closes and only the two come back;
    /// a locked Android phone instead drops one or both of the two for a while and keeps Fast Refresh's. So the
    /// names tell what a count can't: while one the app held when live is still open, changes still reach it.
    ///
    /// An iPhone or iPad: counted on every route it may use (its kind's cable and any other interface but another
    /// kind's cable), as an app opened on the cable can come back on Wi‑Fi. A connection on a cable whose device is
    /// known (`cableOwners`) is that device's alone, as is one from an address a device answered to by its name on
    /// the local network (`wifiOwners`). Any other can't be told, so while another phone in reach is listed on that
    /// server too, one such connection makes the count unknown rather than wrong.
    ///
    /// An Android phone: adb's own connections to the port (its reverse forwarding, which arrives on loopback), while
    /// it is the one Android device adb has, as adb carries every one's alike. Else, or with none there (it may reach
    /// the server over Wi‑Fi), the phone's own table (`androidTable`, its `ss`), which names its connections by its
    /// own ends whichever way they go; without that it can't be told. A table that could not be read can't be told
    /// either. `adbDevices` is how many devices adb has, emulators
    /// included, which are never listed but whose reverse forwarding adb carries alike.
    ///
    /// The Mac's own connections over its network address (a Simulator or a dev client on the LAN URL, DevTools)
    /// arrive like a phone's, and are left out.
    public nonisolated static func appConnections(
        of phone: Phone, port: Int, phones: [Phone], targetsByPort: [Int: [MetroTarget]], known: [String: String],
        established: String?, addresses: MacAddresses, cableInterfaces: [PhoneKind: Set<String>], adbDevices: Int = 1,
        cableOwners: [String: String] = [:], wifiOwners: [String: String] = [:], androidTable: String? = nil
    ) -> Set<String>? {
        guard phone.link != .off, let established else { return nil }
        if phone.kind == .android {
            if adbDevices <= 1, phones.filter({ $0.kind == .android && $0.link != .off }).count == 1 {
                let mine = adbConnections(established: established, port: port)
                if !mine.isEmpty { return mine }
            }
            // A table with no row at all says nothing (a device whose ss prints nothing, or an error): unknown.
            return androidTable.flatMap { table in
                let read = androidConnections(ss: table, port: port, addresses: addresses)
                return read.rows > 0 ? read.held : nil
            }
        }
        let targets = targetsByPort[port] ?? []
        // Another phone on the server whose app's connections can't be told from this one's: any other iPhone or
        // iPad (on Wi‑Fi they come in on the same interface), or an Android phone reaching it over the network rather
        // than through adb. Through adb an Android app's connections are loopback, never counted here.
        let shared = phones.contains { other in
            other.id != phone.id && other.link != .off && isLive(other, targets: targets, known: known)
                && !(other.kind == .android && !adbConnections(established: established, port: port).isEmpty)
        }
        let own = cableInterfaces[phone.kind] ?? []
        let others = cableInterfaces.filter { $0.key != phone.kind }.values.reduce(into: Set<String>()) { $0.formUnion($1) }
            .subtracting(own)
        let me = udidKey(phone.id)
        var mine = Set<String>()
        var untold = Set<String>()
        for connection in liveConnections(established: established, addresses: addresses, ports: [port])
        where !isMacsOwn(peer: connection.peer, addresses: addresses) {
            let name = "\(connection.interface) \(connection.peer)"
            if let owner = cableOwners[connection.interface] ?? wifiOwners[peerHost(connection.peer)] {
                if owner == me { mine.insert(name) }
            } else if !others.contains(connection.interface) {
                untold.insert(name)
            }
        }
        // Another app the server lists that is no phone's in reach (a device on the network that isn't paired, or a
        // Simulator), or two this phone could be: an untold connection may be another device's, so it is this one's
        // only while nothing else could hold it.
        let foreign = targets.contains { target in !phones.contains { isLive($0, targets: [target], known: known) } }
        let twice = targets.filter { known[$0.id] == nil && isLive(phone, targets: [$0], known: known) }.count > 1
        guard shared || foreign || twice else { return mine.union(untold) }
        if untold.isEmpty { return mine }
        // Its own addresses known: an untold connection comes from another's (a stale answer can only lose it some,
        // which reads as out of date, never as live). Not known, or none of them seen while some can't be told
        // (an answer that lists only some of its addresses): can't be told.
        return wifiOwners.values.contains(me) && !mine.isEmpty ? mine : nil
    }

    /// An Android phone's `ss -tnH state established` → its connections to the Mac's server on `port`, through adb's
    /// reverse forwarding (to its own loopback) or over the network (to one of the Mac's addresses), each named by
    /// the phone's end; and every address the phone holds a connection from, which is how its connections over
    /// Wi‑Fi look from the Mac.
    nonisolated static func androidConnections(
        ss: String, port: Int, addresses: MacAddresses
    ) -> (held: Set<String>, own: Set<String>, rows: Int) {
        var held = Set<String>()
        var own = Set<String>()
        var rows = 0
        let loopback: (String) -> Bool = { $0 == "127.0.0.1" || $0 == "::1" }
        for line in TextPattern.lines(ss) {
            let columns = line.split(whereSeparator: \.isWhitespace)
            guard columns.count >= 4, let local = endpoint(String(columns[2])), let peer = endpoint(String(columns[3])) else { continue }
            rows += 1
            if !loopback(local.host) { own.insert(local.host) }
            if peer.port == port, loopback(peer.host) || addresses.byAddress[peer.host] != nil {
                held.insert(loopback(local.host) ? "ss \(local.port)" : "ss \(local.host) \(local.port)")
            }
        }
        return (held, own, rows)
    }

    /// A server's connections over adb's reverse forwarding that it has sent a load's worth of code over, named as
    /// `appConnections` names adb's ("adb 49251"), from `nettop -p <server> -L 1 -m tcp -J bytes_in,bytes_out -n -x`:
    /// "tcp4 127.0.0.1:8081<->127.0.0.1:49251,78993,24379521,". An Android app's reconnects never download; its load
    /// does, over a connection open for half a minute. Nil when nothing was read (no row of the server's at all).
    nonisolated static func downloads(nettop: String, port: Int) -> Set<String>? {
        var found = Set<String>()
        var read = false
        let me = "127.0.0.1:\(port)<->127.0.0.1:"
        for line in TextPattern.lines(nettop) where line.hasPrefix("tcp") {
            read = true
            guard let start = line.range(of: me) else { continue }
            let fields = line[start.upperBound...].split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count >= 3, let peer = Int(fields[0]), let sent = Int(fields[2]), sent >= downloadBytes else { continue }
            found.insert("adb \(peer)")
        }
        return read ? found : nil
    }

    /// "[::ffff:127.0.0.1]:8081", "10.0.0.5:8081", "[fe80::1%wlan0]:8081" → its address, as `hostKey` writes it (an
    /// IPv4 one inside IPv6 as plain IPv4), and port.
    nonisolated static func endpoint(_ text: String) -> (host: String, port: Int)? {
        guard let colon = text.lastIndex(of: ":"), let port = Int(text[text.index(after: colon)...]) else { return nil }
        var host = String(text[..<colon])
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        if host.lowercased().hasPrefix("::ffff:"), !host.dropFirst(7).contains(":") { host = String(host.dropFirst(7)) }
        return (hostKey(host), port)
    }

    /// The connections to each server on `ports` that no phone holds (`owned`, by port) and Niche didn't open (`ownPid`):
    /// another app's (a Simulator's, an emulator's, a device's that isn't paired, a browser's). One from a program on
    /// the Mac (a Simulator's app, an emulator reaching the Mac) is named by that program and its own end, once, not
    /// again by the server's end of it; one from the network by its interface and far end, as a phone's is. adb's are
    /// counted only while `countAdb`: adb then has a device that is no phone in reach (an emulator), whose connections
    /// can't be told from a phone's.
    public nonisolated static func foreign(
        established lsof: String, ports: Set<Int>, addresses: MacAddresses, owned: [Int: Set<String>], ownPid: Int32,
        countAdb: Bool
    ) -> [Int: Set<String>] {
        var found: [Int: Set<String>] = [:]
        let client = #"^(\S+)\s+([0-9]+)\s.*TCP (\S+):([0-9]+)->(\S+):([0-9]+) \(ESTABLISHED\)"#
        for line in lsof.split(separator: "\n") {
            guard let m = TextPattern.first(client, in: String(line)), let command = m[1], let host = m[5],
                  let pid = m[2].flatMap({ Int32($0) }), let own = m[4].flatMap({ Int($0) }),
                  let port = m[6].flatMap({ Int($0) }), ports.contains(port), !ports.contains(own), pid != ownPid
            else { continue }
            // To this Mac's own server, not to one elsewhere on those ports.
            guard host == "127.0.0.1" || host == "[::1]" || isMacsOwn(peer: "\(host):\(port)", addresses: addresses) else { continue }
            if command == "adb" && !countAdb { continue }
            found[port, default: []].insert("local \(command) \(m[3] ?? ""):\(own)")
        }
        for port in ports {
            for connection in liveConnections(established: lsof, addresses: addresses, ports: [port])
            where !isMacsOwn(peer: connection.peer, addresses: addresses) {
                let name = "\(connection.interface) \(connection.peer)"
                if owned[port]?.contains(name) != true { found[port, default: []].insert(name) }
            }
        }
        return found
    }

    /// Whether a connection's far end ("10.10.100.98:54176", "[fe80:1d::8e31:…]:54167") is one of the Mac's own
    /// addresses.
    nonisolated static func isMacsOwn(peer: String, addresses: MacAddresses) -> Bool {
        if peer.hasPrefix("["), let close = peer.firstIndex(of: "]") {
            let host = String(peer[peer.index(after: peer.startIndex)..<close])
            // A link-local address as lsof writes it carries its scope: "fe80:1d::…" is the Mac's "fe80::…".
            if let m = TextPattern.first(#"^fe80:[0-9a-f]+::(.+)$"#, in: host), let rest = m[1] {
                return addresses.byAddress["fe80::\(rest)"] != nil
            }
            return canonicalIPv6(host).map { addresses.byAddress[$0] != nil } ?? false
        }
        guard let colon = peer.lastIndex(of: ":") else { return false }
        return addresses.byAddress[String(peer[..<colon])] != nil
    }

    /// adb's connections to the server on `port`, each named by adb's end of it: what an Android phone's app holds
    /// through `adb reverse`. Read from adb's own lines, not the server's loopback ones, which Niche's own reads and a
    /// debugger on the Mac share.
    nonisolated static func adbConnections(established lsof: String, port: Int) -> Set<String> {
        var found = Set<String>()
        for line in lsof.split(separator: "\n") where line.hasPrefix("adb ") {
            let pattern = #"TCP (?:127\.0\.0\.1|\[::1\]):([0-9]+)->(?:127\.0\.0\.1|\[::1\]):([0-9]+) \(ESTABLISHED\)"#
            guard let m = TextPattern.first(pattern, in: String(line)), m[2].flatMap({ Int($0) }) == port, let mine = m[1] else { continue }
            found.insert("adb \(mine)")
        }
        return found
    }

    /// The lowest of `livePorts`: where the plugin's `livePort` closure in `checkDevices` would put the phone.
    public nonisolated static func livePort(
        of phone: Phone, targetsByPort: [Int: [MetroTarget]], known: [String: String], established: String?,
        addresses: MacAddresses, cableInterfaces: [PhoneKind: Set<String>], usb: Set<PhoneKind>
    ) -> Int? {
        livePorts(
            of: phone, targetsByPort: targetsByPort, known: known, established: established, addresses: addresses,
            cableInterfaces: cableInterfaces, usb: usb
        ).first
    }

    /// Every port, lowest first, whose server lists the phone's app while a connection to that port is still alive
    /// (any on Wi‑Fi, or on its own kind's cable while that kind is plugged in; another kind's cable counts for
    /// nothing, so an iPad's connection never vouches for an iPhone). Which of them it is live on is
    /// `freshestPort`'s call. Android is not
    /// checked for a live connection (adb reverse comes in on loopback), nor is anything when `established` could
    /// not be read. `targetsByPort` holds only the servers that answered. A phone that is off is live nowhere: else an
    /// unreachable second iPhone would read as live on the first one's app.
    public nonisolated static func livePorts(
        of phone: Phone, targetsByPort: [Int: [MetroTarget]], known: [String: String], established: String?,
        addresses: MacAddresses, cableInterfaces: [PhoneKind: Set<String>], usb: Set<PhoneKind>
    ) -> [Int] {
        guard phone.link != .off else { return [] }
        let own = cableInterfaces[phone.kind] ?? []
        let others = cableInterfaces.filter { $0.key != phone.kind }.values.reduce(into: Set<String>()) { $0.formUnion($1) }
            .subtracting(own)
        return targetsByPort.keys.sorted().filter { port in
            guard isLive(phone, targets: targetsByPort[port] ?? [], known: known) else { return false }
            guard let established, phone.kind != .android else { return true }
            let links = serverLinks(
                established: established, addresses: addresses, cableInterfaces: own, ignoring: others, ports: [port]
            )
            return links.wifi || (usb.contains(phone.kind) && links.cable)
        }
    }
}
