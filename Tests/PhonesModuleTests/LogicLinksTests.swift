import Foundation
import NotchCore
import Testing
@testable import PhonesModule

// Ported from build-watch's tests/device.test.ts: how the phone reaches the app server, and a failed Connect's words.

@Suite("Phones logic: links and errors")
struct LogicLinksTests {
    let cable: Set<String> = ["en9", "en14", "en15"]
    var mine: MacAddresses { PhonesLogic.macAddresses(ifconfig: Fixtures.ifconfig) }

    @Test func findsTheCableInterfaceForEachKindFromTheDeviceTree() {
        #expect(PhonesLogic.cableInterfaces(ioregTree: Fixtures.ioregNetworkTree) == [.iPhone: ["en9", "en14"], .iPad: ["en17"]])
        #expect(PhonesLogic.cableInterfaces(ioregTree: "").isEmpty)
    }

    @Test func readsTheMacAddressesButLoopback() {
        #expect(mine.byAddress["10.10.100.98"] == "en0")
        #expect(mine.byAddress["127.0.0.1"] == nil)
        #expect(mine.byAddress["fe80::4a2:61f0:b3e7:12c5"] == "en0")
        #expect(mine.byScope[14] == "en0")
        #expect(mine.byScope[1] == nil)
    }

    @Test func aConnectionOnTheCurrentCableAddressIsByCable() {
        #expect(PhonesLogic.serverLinks(established: Fixtures.lsofEstablishedCable, addresses: mine, cableInterfaces: cable)
            == ServerLinks(cable: true, wifi: false))
    }

    @Test func connectionsOnOldCableAddressesAreDead() {
        #expect(PhonesLogic.serverLinks(established: Fixtures.lsofEstablishedOldCable, addresses: mine, cableInterfaces: cable)
            == ServerLinks(cable: false, wifi: false))
    }

    @Test func onceTheCableIsOutItsConnectionIsDead() throws {
        let cut = try #require(Fixtures.ifconfig.range(of: "en14:"))
        let unplugged = PhonesLogic.macAddresses(ifconfig: String(Fixtures.ifconfig[..<cut.lowerBound]))
        #expect(PhonesLogic.serverLinks(established: Fixtures.lsofEstablishedCable, addresses: unplugged, cableInterfaces: cable)
            == ServerLinks(cable: false, wifi: false))
    }

    @Test func aSecondSessionsAppServerOn8082CountsOthersDoNot() {
        let on8082 = Fixtures.lsofEstablishedByName.replacingOccurrences(of: "]:8081->", with: "]:8082->")
        #expect(PhonesLogic.serverLinks(established: on8082, addresses: mine, cableInterfaces: cable) == ServerLinks(cable: false, wifi: false))
        #expect(PhonesLogic.serverLinks(established: on8082, addresses: mine, cableInterfaces: cable, ports: [8081, 8082])
            == ServerLinks(cable: false, wifi: true))
    }

    @Test func theLocalNameComesInOverWifiOnIPv6() {
        #expect(PhonesLogic.serverLinks(established: Fixtures.lsofEstablishedByName, addresses: mine, cableInterfaces: cable)
            == ServerLinks(cable: false, wifi: true))
    }

    @Test func theMacsOtherIPv6AddressesCountTooAndLoopbackStillDoesNot() {
        let global = PhonesLogic.macAddresses(ifconfig: Fixtures.ifconfigGlobalIPv6)
        #expect(global.byAddress["2001:db8:4a2:1::1c5"] == "en0")
        #expect(global.byAddress["2001:db8:4a2:1:9d04:2e6a:c17f:b385"] == "en0")
        #expect(global.byAddress["fd12:3456:789a::5"] == "en0")
        #expect(global.byAddress["::1"] == nil)
        // The link-local address keeps its own entry, once.
        #expect(global.byAddress["fe80::4a2:61f0:b3e7:12c5"] == "en0" && global.byScope == [14: "en0"])
        func links(_ port: Int) -> ServerLinks {
            PhonesLogic.serverLinks(established: Fixtures.lsofEstablishedGlobalIPv6, addresses: global, cableInterfaces: cable, ports: [port])
        }
        #expect(links(8081) == ServerLinks(cable: false, wifi: true))
        #expect(links(8082) == ServerLinks(cable: false, wifi: true))
        // An address the Mac no longer has, and loopback, are no connection.
        #expect(links(8083) == ServerLinks(cable: false, wifi: false))
        #expect(links(8084) == ServerLinks(cable: false, wifi: false))
        // One address, spelled two ways, meets.
        #expect(PhonesLogic.canonicalIPv6("2001:DB8:4A2:1:0:0:0:1C5") == "2001:db8:4a2:1::1c5")
        #expect(PhonesLogic.canonicalIPv6("10.0.0.1") == nil)
    }

    @Test func anIPv6ConnectionWhoseAddressTheMacNoLongerHasIsDead() {
        let changed = PhonesLogic.macAddresses(ifconfig: Fixtures.ifconfig.replacingOccurrences(of: "fe80::4a2:61f0:b3e7:12c5", with: "fe80::aaaa:bbbb:cccc:dddd"))
        #expect(PhonesLogic.serverLinks(established: Fixtures.lsofEstablishedByName, addresses: changed, cableInterfaces: cable)
            == ServerLinks(cable: false, wifi: false))
    }

    /// What a phone's app held in the test with a real iPhone: the two connections that reconnect by themselves and
    /// Fast Refresh's, some on the cable and some on the Wi‑Fi, and loopback (the Mac's own tools) left out.
    @Test func findsTheDeviceBehindEachCable() {
        let tree = """
        +-o Root  <class IORegistryEntry>
                        +-o iPhone@01100000  <class IOUSBHostDevice, id 0x10010d879, registered, matched, active>
                          +-o NCM Data@4  <class IOUSBHostInterface>
                              +-o en14  <class IOEthernetInterface, id 0x100033b42>
        +-o Root  <class IORegistryEntry>
                        +-o iPhone@01200000  <class IOUSBHostDevice, id 0x10010e001, registered, matched, active>
                              +-o en17  <class IOEthernetInterface, id 0x100033a4c>
        +-o Root  <class IORegistryEntry>
                        +-o iPad@01300000  <class IOUSBHostDevice, id 0x10010e002, registered, matched, active>
                              +-o en18  <class IOEthernetInterface, id 0x100033a4d>
        +-o Root  <class IORegistryEntry>
                        +-o USB 10/100/1000 LAN@1  <class IOUSBHostDevice, id 0x3>
                              +-o en8  <class IOEthernetInterface, id 0x4>

        """
        let usb = """
          | +-o iPhone@01100000  <class IOUSBHostDevice, id 0x10010d879, registered, matched, active, busy 0 (1374 ms), retain 65>
          |   {
          |       "USB Product Name" = "iPhone"
          |       "USB Serial Number" = "00008120000C6C6A1162601E"
          |   }
          | +-o iPhone@01200000  <class IOUSBHostDevice, id 0x10010e001, registered, matched, active, busy 0 (1 ms), retain 60>
          |   {
          |       "USB Serial Number" = "00008110001A2B3C4D5E6F70"
          |   }
          | +-o iPad@01300000  <class IOUSBHostDevice, id 0x10010e002, registered, matched, active, busy 0 (1 ms), retain 60>
          |   {
          |   }
          | +-o USB 10/100/1000 LAN@1  <class IOUSBHostDevice, id 0x3, registered>
          |   {
          |       "USB Serial Number" = "000001"
          |   }

        """
        // The iPad's serial isn't given: its cable is told by its kind alone. A LAN adapter is no phone.
        #expect(PhonesLogic.cableOwners(ioregTree: tree, usb: usb) == [
            "en14": "00008120000C6C6A1162601E", "en17": "00008110001A2B3C4D5E6F70",
        ])
        #expect(PhonesLogic.udidKey("00008120-000c6c6a1162601e") == "00008120000C6C6A1162601E")
        #expect(PhonesLogic.cableOwners(ioregTree: tree, usb: "").isEmpty)
        // A round's link facts carry them, from the same two listings.
        let facts = PhonesModule.linkFacts(
            established: CommandResult(status: 0, stdout: Data(Fixtures.lsofEstablishedOldCable.utf8)),
            ifconfig: CommandResult(status: 0, stdout: Data(Fixtures.ifconfig.utf8)),
            tree: CommandResult(status: 0, stdout: Data(tree.utf8)), usb: [.iPhone], usbText: usb, rules: .standard
        )
        #expect(facts.cableOwners == ["en14": "00008120000C6C6A1162601E", "en17": "00008110001A2B3C4D5E6F70"])
    }

    @Test func countsEachIPhoneOnItsOwnCable() {
        let mine = PhonesLogic.macAddresses(ifconfig: Fixtures.ifconfig + """
        en17: flags=8863<UP> mtu 1500
        \tinet6 fe80::1111:2222:3333:4444%en17 prefixlen 64 secured scopeid 0x1e

        """)
        let first = Phone(name: "Åsa's iPhone", kind: .iPhone, id: "00008120-000C6C6A1162601E", link: .cable)
        let second = Phone(name: "Test iPhone", kind: .iPhone, id: "00008110-001A2B3C4D5E6F70", link: .cable)
        let byPort = [8081: [
            MetroTarget(name: "Åsa's iPhone", id: "a", pages: ["a-1"]), MetroTarget(name: "Test iPhone", id: "b", pages: ["b-1"]),
        ]]
        let table = """
        node 9465 alex 21u IPv6 0x6 0t0 TCP [fe80:1d::8e31:5d07:a4c2:6b19]:8081->[fe80:1d::98:39a2:95fc:785c]:54167 (ESTABLISHED)
        node 9465 alex 22u IPv6 0x7 0t0 TCP [fe80:1d::8e31:5d07:a4c2:6b19]:8081->[fe80:1d::98:39a2:95fc:785c]:54168 (ESTABLISHED)
        node 9465 alex 23u IPv6 0x8 0t0 TCP [fe80:1e::1111:2222:3333:4444]:8081->[fe80:1e::5:6:7:8]:60001 (ESTABLISHED)

        """
        let owners = ["en14": "00008120000C6C6A1162601E", "en17": "00008110001A2B3C4D5E6F70"]
        func held(_ phone: Phone, owners: [String: String] = owners, established: String = table) -> Set<String>? {
            PhonesLogic.appConnections(
                of: phone, port: 8081, phones: [first, second], targetsByPort: byPort, known: [:], established: established,
                addresses: mine, cableInterfaces: [.iPhone: ["en14", "en17"]], cableOwners: owners
            )
        }
        #expect(held(first)?.count == 2)
        #expect(held(second) == ["en17 [fe80:1e::5:6:7:8]:60001"])
        // Without the devices behind the cables, two iPhones' connections can't be told apart.
        #expect(held(first, owners: [:]) == nil)
        // One on Wi‑Fi besides: whose that connection is can't be told, so neither count is known.
        let wifi = table + "node 9465 alex 24u IPv6 0x9 0t0 TCP 10.10.100.98:8081->10.10.100.97:54176 (ESTABLISHED)\n"
        #expect(held(first, established: wifi) == nil)
    }

    @Test func readsEachDevicesNameOnTheLocalNetwork() {
        let json = """
        {"info":{"outcome":"success"},"result":{"devices":[
        {"hardwareProperties":{"udid":"9B487E06-5FF4-4034-813A-7BF164685FD7"},"connectionProperties":{"potentialHostnames":[]}},
        {"hardwareProperties":{"udid":"00008120-000C6C6A1162601E"},"connectionProperties":{"potentialHostnames":[
        "Manss-iPhone.coredevice.local","D5FB8DE6-7302-5C16-9BDF-47CB1856AAD2.coredevice.local","00008120-000C6C6A1162601E.coredevice.local"]}},
        {"hardwareProperties":{"udid":"00008112-001179A11E81A01E"},"connectionProperties":{"potentialHostnames":[
        "C2D83427-72E8-55A6-8745-8B411EE9490B.coredevice.local","00008112-001179A11E81A01E.coredevice.local"]}}
        ]}}
        """
        #expect(PhonesLogic.appleHostnames(devicectlJSON: Data(json.utf8)) == ["00008120000C6C6A1162601E": "Manss-iPhone.local"])
        #expect(PhonesLogic.appleHostnames(devicectlJSON: Data("not json".utf8)).isEmpty)
        let answer = """
        name: manss-iphone.local
        ipv6_address: fe80:e::18b2:be2d:cd11:cccf

        name: manss-iphone.local
        ip_address: 192.168.1.97

        """
        #expect(PhonesLogic.hostAddresses(dscacheutil: answer) == ["fe80::18b2:be2d:cd11:cccf", "192.168.1.97"])
        // lsof's far end and dscacheutil's answer meet however each writes the address.
        #expect(PhonesLogic.peerHost("[fe80:e::18b2:be2d:cd11:cccf]:54176") == "fe80::18b2:be2d:cd11:cccf")
        #expect(PhonesLogic.peerHost("192.168.1.97:54176") == "192.168.1.97")
        #expect(PhonesLogic.hostKey("FE80::18B2:BE2D:CD11:CCCF%en0") == "fe80::18b2:be2d:cd11:cccf")
        // An address two phones answered to tells neither.
        #expect(PhonesLogic.wifiOwners(["A": ["10.0.0.1", "10.0.0.9"], "B": ["10.0.0.2", "10.0.0.9"]]) == [
            "10.0.0.1": "A", "10.0.0.2": "B",
        ])
    }

    @Test func countsEachIPhoneOnWiFiByTheAddressItAnswersTo() {
        let first = Phone(name: "Åsa's iPhone", kind: .iPhone, id: "00008120-000C6C6A1162601E", link: .wifi)
        let iPad = Phone(name: "Åsa's iPad", kind: .iPad, id: "00008112-001179A11E81A01E", link: .wifi)
        let byPort = [8081: [
            MetroTarget(name: "Åsa's iPhone", id: "a", pages: ["a-1"]), MetroTarget(name: "Åsa's iPad", id: "b", pages: ["b-1"]),
        ]]
        let table = """
        node 9465 alex 21u IPv6 0x6 0t0 TCP [fe80:e::4a2:61f0:b3e7:12c5]:8081->[fe80:e::18b2:be2d:cd11:cccf]:54167 (ESTABLISHED)
        node 9465 alex 22u IPv6 0x7 0t0 TCP 10.10.100.98:8081->10.10.100.97:54176 (ESTABLISHED)
        node 9465 alex 23u IPv6 0x8 0t0 TCP 10.10.100.98:8081->10.10.100.67:60001 (ESTABLISHED)

        """
        let owners = PhonesLogic.wifiOwners([
            "00008120000C6C6A1162601E": ["fe80::18b2:be2d:cd11:cccf", "10.10.100.97"], "00008112001179A11E81A01E": ["10.10.100.67"],
        ])
        func held(_ phone: Phone, owners: [String: String] = owners) -> Set<String>? {
            PhonesLogic.appConnections(
                of: phone, port: 8081, phones: [first, iPad], targetsByPort: byPort, known: [:], established: table,
                addresses: mine, cableInterfaces: [:], wifiOwners: owners
            )
        }
        #expect(held(first)?.count == 2)
        #expect(held(iPad) == ["en0 10.10.100.67:60001"])
        // An address no name answered with: not the iPhone's, whose own are known; the iPad's can't be told.
        let partly = owners.filter { $0.key != "10.10.100.67" }
        #expect(held(first, owners: partly)?.count == 2)
        #expect(held(iPad, owners: partly) == nil)
    }

    @Test func readsAnAndroidPhonesOwnConnections() {
        // A Samsung through adb reverse (three to its own loopback), one over Wi‑Fi to the Mac (10.10.100.98), the
        // reverse's own listener on the phone, and connections to elsewhere.
        let ss = """
        0      0         [::ffff:192.168.1.220]:57508              [::ffff:3.164.230.88]:443
        0      0         [::ffff:127.0.0.1]:59482                 [::ffff:127.0.0.1]:8081
        0      0         [::ffff:127.0.0.1]:34698                 [::ffff:127.0.0.1]:8081
        0      0         [::ffff:127.0.0.1]:38840                 [::ffff:127.0.0.1]:8081
        0      0         [::ffff:127.0.0.1]:8081                  [::ffff:127.0.0.1]:34698
        0      0         [::ffff:10.10.100.20]:41000              [::ffff:10.10.100.98]:8081
        0      0         10.10.100.20:41001                       10.10.100.99:8081

        """
        let read = PhonesLogic.androidConnections(ss: ss, port: 8081, addresses: mine)
        #expect(read.held == ["ss 59482", "ss 34698", "ss 38840", "ss 10.10.100.20 41000"])
        #expect(read.own == ["192.168.1.220", "10.10.100.20"])
        #expect(PhonesLogic.androidConnections(ss: ss, port: 8082, addresses: mine).held.isEmpty)
    }

    @Test func countsEachAndroidPhoneByItsOwnTable() {
        let samsung = Phone(name: "SM-A556B", kind: .android, id: "R5CY534Q0FD", link: .cable)
        let pixel = Phone(name: "Pixel 8", kind: .android, id: "39021FDH", link: .cable)
        let byPort = [8081: [
            MetroTarget(name: "SM-A556B - 17 - API 37", id: "s", pages: ["s-1"]), MetroTarget(name: "Pixel 8 - 16 - API 36", id: "p", pages: ["p-1"]),
        ]]
        let adb = """
        adb 50158 alex 9u IPv4 0xc 0t0 TCP 127.0.0.1:53303->127.0.0.1:8081 (ESTABLISHED)
        adb 50158 alex 10u IPv4 0xd 0t0 TCP 127.0.0.1:53304->127.0.0.1:8081 (ESTABLISHED)

        """
        let samsungTable = "0 0 [::ffff:127.0.0.1]:59482 [::ffff:127.0.0.1]:8081\n"
        func held(_ phone: Phone, phones: [Phone], adbDevices: Int, table: String?) -> Set<String>? {
            PhonesLogic.appConnections(
                of: phone, port: 8081, phones: phones, targetsByPort: byPort, known: [:], established: adb, addresses: mine,
                cableInterfaces: [:], adbDevices: adbDevices, androidTable: table
            )
        }
        // Alone on adb: adb's own connections, as before.
        #expect(held(samsung, phones: [samsung], adbDevices: 1, table: samsungTable) == ["adb 53303", "adb 53304"])
        // Beside another Android device adb carries both alike: the phone's own table tells its own.
        #expect(held(samsung, phones: [samsung, pixel], adbDevices: 2, table: samsungTable) == ["ss 59482"])
        #expect(held(samsung, phones: [samsung], adbDevices: 2, table: samsungTable) == ["ss 59482"])
        #expect(held(samsung, phones: [samsung, pixel], adbDevices: 2, table: nil) == nil)
        // An app that holds none, by its own table, holds none; a table with no row at all says nothing.
        #expect(held(pixel, phones: [samsung, pixel], adbDevices: 2, table: "0 0 10.0.0.2:4100 3.1.2.3:443\n") == [])
        #expect(held(pixel, phones: [samsung, pixel], adbDevices: 2, table: "") == nil)
        #expect(held(pixel, phones: [samsung, pixel], adbDevices: 2, table: "ss: not found\n") == nil)
    }

    @Test func countsAnIPhoneBesideAnAndroidPhoneOnWiFi() {
        let iPhone = Phone(name: "Åsa's iPhone", kind: .iPhone, id: "00008120-000C6C6A1162601E", link: .wifi)
        let samsung = Phone(name: "SM-A556B", kind: .android, id: "R5CY534Q0FD", link: .wifi)
        let byPort = [8081: [
            MetroTarget(name: "Åsa's iPhone", id: "a", pages: ["a-1"]), MetroTarget(name: "SM-A556B - 17 - API 37", id: "s", pages: ["s-1"]),
        ]]
        let table = """
        node 9465 alex 22u IPv6 0x7 0t0 TCP 10.10.100.98:8081->10.10.100.97:54176 (ESTABLISHED)
        node 9465 alex 23u IPv6 0x8 0t0 TCP 10.10.100.98:8081->10.10.100.20:41000 (ESTABLISHED)

        """
        let samsungTable = "0 0 [::ffff:10.10.100.20]:41000 [::ffff:10.10.100.98]:8081\n"
        func held(_ owners: [String: Set<String>]) -> Set<String>? {
            PhonesLogic.appConnections(
                of: iPhone, port: 8081, phones: [iPhone, samsung], targetsByPort: byPort, known: [:], established: table,
                addresses: mine, cableInterfaces: [:], wifiOwners: PhonesLogic.wifiOwners(owners)
            )
        }
        let samsungOwn = PhonesLogic.androidConnections(ss: samsungTable, port: 0, addresses: mine).own
        // The Samsung's own table says which address is its: the rest is the iPhone's once its name answers.
        #expect(held(["R5CY534Q0FD": samsungOwn, "00008120000C6C6A1162601E": ["10.10.100.97"]]) == ["en0 10.10.100.97:54176"])
        #expect(held(["R5CY534Q0FD": samsungOwn]) == nil)
    }

    /// Another app on the server that is no phone's in reach (a Simulator, a device on the network not paired): a
    /// lone iPhone's untold connections may be its, so they count only once its own addresses are known, and then
    /// only those.
    @Test func anotherAppOnTheServerMakesUntoldConnectionsUnknown() {
        let iPhone = Phone(name: "Åsa's iPhone", kind: .iPhone, id: "00008120-000C6C6A1162601E", link: .wifi)
        let byPort = [8081: [MetroTarget(name: "iPhone", id: "abc", pages: ["abc-2"]), MetroTarget(name: "Pixel 7", id: "x", pages: ["x-1"])]]
        let table = """
        node 9465 alex 22u IPv6 0x7 0t0 TCP 10.10.100.98:8081->10.10.100.97:54176 (ESTABLISHED)
        node 9465 alex 23u IPv6 0x8 0t0 TCP 10.10.100.98:8081->10.10.100.31:41000 (ESTABLISHED)

        """
        func held(_ owners: [String: String], targets: [MetroTarget] = byPort[8081]!) -> Set<String>? {
            PhonesLogic.appConnections(
                of: iPhone, port: 8081, phones: [iPhone], targetsByPort: [8081: targets], known: [:], established: table,
                addresses: mine, cableInterfaces: [:], wifiOwners: owners
            )
        }
        #expect(held([:]) == nil)
        #expect(held(["10.10.100.97": "00008120000C6C6A1162601E"]) == ["en0 10.10.100.97:54176"])
        // Its known addresses none of those seen: its answer may list only some of them, so it can't be told.
        #expect(held(["10.10.100.50": "00008120000C6C6A1162601E"]) == nil)
        // Alone on the server: all of them are its.
        #expect(held([:], targets: [byPort[8081]![0]])?.count == 2)
        // Two apps it could be, neither learned: the same.
        #expect(held([:], targets: [byPort[8081]![0], MetroTarget(name: "iPhone", id: "def", pages: ["def-2"])]) == nil)
    }

    @Test func countsAnAppsConnectionsOnEveryRouteItUses() throws {
        let iPhone = Phone(name: "Åsa's iPhone", kind: .iPhone, id: "u1", link: .cable)
        // The iPhone's app alone on the server (see `anotherAppOnTheServerMakesUntoldConnectionsUnknown`).
        let byPort = [8081: PhonesLogic.targets(metroJSON: Data(Fixtures.metroList.utf8)).filter { $0.id != "sim" }]
        let table = """
        node 9465 alex 14u IPv6 0x1 0t0 TCP [::1]:8081->[::1]:61534 (ESTABLISHED)
        node 9465 alex 21u IPv6 0x6 0t0 TCP [fe80:1d::8e31:5d07:a4c2:6b19]:8081->[fe80:1d::98:39a2:95fc:785c]:54167 (ESTABLISHED)
        node 9465 alex 22u IPv6 0x7 0t0 TCP [fe80:1d::8e31:5d07:a4c2:6b19]:8081->[fe80:1d::98:39a2:95fc:785c]:54168 (ESTABLISHED)
        node 9465 alex 23u IPv6 0x8 0t0 TCP 10.10.100.98:8081->10.10.100.97:54176 (ESTABLISHED)
        node 9465 alex 24u IPv6 0x9 0t0 TCP 10.10.100.98:8082->10.10.100.97:54177 (ESTABLISHED)

        """
        func count(_ phone: Phone = iPhone, phones: [Phone]? = nil, established: String? = table, addresses: MacAddresses? = nil) -> Int? {
            PhonesLogic.appConnections(
                of: phone, port: 8081, phones: phones ?? [phone], targetsByPort: byPort, known: [:], established: established,
                addresses: addresses ?? mine, cableInterfaces: [.iPhone: cable]
            )?.count
        }
        #expect(count() == 3)
        // The cable pulled: its interface is gone, and the server's sockets on it are dead though still listed.
        let cut = try #require(Fixtures.ifconfig.range(of: "en14:"))
        #expect(count(addresses: PhonesLogic.macAddresses(ifconfig: String(Fixtures.ifconfig[..<cut.lowerBound]))) == 1)
        // Another iPhone in reach listed there too: connections carry no name, so it can't be told.
        let second = Phone(name: "Test iPhone", kind: .iPhone, id: "u2", link: .wifi)
        #expect(count(phones: [iPhone, second]) == nil)
        // An Android phone on it too: through adb its connections are loopback and its own, so the iPhone's are still
        // told; over the network, without adb's, they can't be.
        let samsung = Phone(name: "SM-A556B", kind: .android, id: "R5", link: .cable)
        let withSamsung = [8081: byPort[8081]! + [MetroTarget(name: "SM-A556B - 17 - API 37", id: "6a29", pages: ["6a29-1"])]]
        func countBeside(_ established: String) -> Int? {
            PhonesLogic.appConnections(
                of: iPhone, port: 8081, phones: [iPhone, samsung], targetsByPort: withSamsung, known: [:], established: established,
                addresses: mine, cableInterfaces: [.iPhone: cable]
            )?.count
        }
        #expect(countBeside(table + "adb 50158 alex 9u IPv4 0xc 0t0 TCP 127.0.0.1:53303->127.0.0.1:8081 (ESTABLISHED)\n") == 3)
        #expect(countBeside(table) == nil)
        // An iPad on it too: on Wi‑Fi its connections come in where the iPhone's do.
        let iPad = Phone(name: "Åsa's iPad", kind: .iPad, id: "a1", link: .wifi)
        let withIPad = [8081: byPort[8081]! + [MetroTarget(name: "iPad", id: "pad", pages: ["pad-1"])]]
        #expect(PhonesLogic.appConnections(
            of: iPhone, port: 8081, phones: [iPhone, iPad], targetsByPort: withIPad, known: [:], established: table,
            addresses: mine, cableInterfaces: [.iPhone: cable]
        ) == nil)
        // An iPad's cable never counts for an iPhone.
        #expect(PhonesLogic.appConnections(
            of: iPhone, port: 8081, phones: [iPhone], targetsByPort: byPort, known: [:], established: table, addresses: mine,
            cableInterfaces: [.iPhone: ["en9"], .iPad: ["en14"]]
        )?.count == 1)
        // Each named by its far end, so the same connection is known again in the next reading.
        let names = PhonesLogic.appConnections(
            of: iPhone, port: 8081, phones: [iPhone], targetsByPort: byPort, known: [:], established: table, addresses: mine,
            cableInterfaces: [.iPhone: cable]
        )
        #expect(names?.contains { $0.hasSuffix("[fe80:1d::98:39a2:95fc:785c]:54167") } == true)
        #expect(names?.contains { $0.hasSuffix("10.10.100.97:54176") } == true)
        // The Mac's own connections over its network address (a Simulator, DevTools on the LAN URL), IPv4 and
        // link-local IPv6 alike, are not the phone's.
        let own = table
            + "node 9465 alex 25u IPv6 0xa 0t0 TCP 10.10.100.98:8081->10.10.100.98:54190 (ESTABLISHED)\n"
            + "node 9465 alex 26u IPv6 0xb 0t0 TCP [fe80:1d::8e31:5d07:a4c2:6b19]:8081->[fe80:1d::8e31:5d07:a4c2:6b19]:54191 (ESTABLISHED)\n"
        #expect(count(established: own) == 3)
        // An Android phone with no adb connection there (none in this table) can't be told; nor can an unread table.
        #expect(count(Phone(name: "Pixel 8", kind: .android, id: "p1", link: .cable)) == nil)
        #expect(count(established: nil) == nil)
    }

    /// What adb held in the test with a real Android phone: its ends of the reverse forwarding, named by adb's port,
    /// and not the server's loopback ends nor Niche's own reads. Only while it is the one Android phone in reach.
    @Test func readsAnAndroidAppsConnectionsFromAdb() {
        let pixel = Phone(name: "Pixel 8", kind: .android, id: "p1", link: .cable)
        let table = """
        node 1178 alex 30u IPv4 0x1 0t0 TCP 127.0.0.1:8081->127.0.0.1:62287 (ESTABLISHED)
        node 1178 alex 31u IPv4 0x2 0t0 TCP 127.0.0.1:8081->127.0.0.1:61829 (ESTABLISHED)
        node 1178 alex 32u IPv4 0x3 0t0 TCP 127.0.0.1:8081->127.0.0.1:64000 (ESTABLISHED)
        adb 50158 alex 12u IPv4 0x4 0t0 TCP 127.0.0.1:62287->127.0.0.1:8081 (ESTABLISHED)
        adb 50158 alex 13u IPv4 0x5 0t0 TCP 127.0.0.1:61829->127.0.0.1:8081 (ESTABLISHED)
        adb 50158 alex 14u IPv4 0x6 0t0 TCP 127.0.0.1:61900->127.0.0.1:8082 (ESTABLISHED)
        Niche 777 alex 9u IPv4 0x7 0t0 TCP 127.0.0.1:64000->127.0.0.1:8081 (ESTABLISHED)

        """
        func read(_ phones: [Phone], port: Int = 8081) -> Set<String>? {
            PhonesLogic.appConnections(
                of: pixel, port: port, phones: phones, targetsByPort: [:], known: [:], established: table, addresses: mine,
                cableInterfaces: [:]
            )
        }
        #expect(read([pixel]) == ["adb 62287", "adb 61829"])
        #expect(read([pixel], port: 8082) == ["adb 61900"])
        #expect(read([pixel], port: 8083) == nil)
        // Two Android phones: adb carries both alike.
        #expect(read([pixel, Phone(name: "Galaxy", kind: .android, id: "p2", link: .wifi)]) == nil)
        // One out of reach doesn't count.
        #expect(read([pixel, Phone(name: "Galaxy", kind: .android, id: "p2", link: .off)]) != nil)
        // An emulator running too: never listed, but adb carries its connections alike.
        #expect(PhonesLogic.appConnections(
            of: pixel, port: 8081, phones: [pixel], targetsByPort: [:], known: [:], established: table, addresses: mine,
            cableInterfaces: [:], adbDevices: 2
        ) == nil)
        #expect(PhonesLogic.adbDeviceCount("List of devices attached\nR5 device usb:1\nemulator-5554 device\nX offline\n\n") == 3)
    }

    @Test func liveOnAPortWhileAConnectionToItIsAlive() {
        let iPhone = Phone(name: "Åsa's iPhone", kind: .iPhone, id: "u1", link: .cable)
        let byPort = [8081: PhonesLogic.targets(metroJSON: Data(Fixtures.metroList.utf8))]
        func port(_ phone: Phone = iPhone, established: String?, usb: Set<PhoneKind> = [.iPhone]) -> Int? {
            PhonesLogic.livePort(of: phone, targetsByPort: byPort, known: [:], established: established, addresses: mine,
                                 cableInterfaces: [.iPhone: cable], usb: usb)
        }
        #expect(port(established: Fixtures.lsofEstablishedCable) == 8081)
        // Listed, but the only connection is on the cable and no iPhone is plugged in.
        #expect(port(established: Fixtures.lsofEstablishedCable, usb: []) == nil)
        #expect(port(established: Fixtures.lsofEstablishedOldCable) == nil)
        #expect(port(established: Fixtures.lsofEstablishedByName, usb: []) == 8081)
        // lsof could not be read: the server's list decides.
        #expect(port(established: nil) == 8081)
        // An unreachable second iPhone, nothing learned: not live on the first one's app.
        let away = Phone(name: "Test iPhone", kind: .iPhone, id: "u2", link: .off)
        #expect(port(away, established: Fixtures.lsofEstablishedByName) == nil)
        // Android comes in through adb on loopback: the list decides.
        let samsung = Phone(name: "SM S911B", kind: .android, id: "RF8T1", link: .cable)
        #expect(PhonesLogic.livePort(of: samsung, targetsByPort: [8082: [MetroTarget(name: "SM-S911B - 14 - API 34", id: "x")]], known: [:],
                                     established: "", addresses: mine, cableInterfaces: [.iPhone: cable], usb: []) == 8082)
    }

    @Test func anIPadOnTheCableNeverVouchesForAnIPhone() {
        // iPhone on en14 (172.20.34.106), iPad on en17 (172.20.40.2); both listed on 8081, only the iPad connected.
        let addresses = MacAddresses(byAddress: ["172.20.34.106": "en14", "172.20.40.2": "en17", "10.10.100.98": "en0"])
        let byPort = [8081: [MetroTarget(name: "iPhone", id: "a"), MetroTarget(name: "iPad", id: "b")]]
        let cables: [PhoneKind: Set<String>] = [.iPhone: ["en14"], .iPad: ["en17"]]
        let iPadOnly = "node 9465 alex 19u IPv6 0x2 0t0 TCP 172.20.40.2:8081->172.20.40.9:56456 (ESTABLISHED)\n"
        func port(_ phone: Phone, _ established: String) -> Int? {
            PhonesLogic.livePort(of: phone, targetsByPort: byPort, known: [:], established: established, addresses: addresses,
                                 cableInterfaces: cables, usb: [.iPhone, .iPad])
        }
        let iPhone = Phone(name: "Åsa's iPhone", kind: .iPhone, id: "u1", link: .cable)
        let iPad = Phone(name: "iPad", kind: .iPad, id: "u2", link: .cable)
        #expect(port(iPad, iPadOnly) == 8081)
        #expect(port(iPhone, iPadOnly) == nil)
        // On its own cable, or on Wi‑Fi, the iPhone is live.
        #expect(port(iPhone, iPadOnly.replacingOccurrences(of: "172.20.40.2:", with: "172.20.34.106:")) == 8081)
        #expect(port(iPhone, iPadOnly.replacingOccurrences(of: "172.20.40.2:", with: "10.10.100.98:")) == 8081)
    }

    @Test func withoutTheMacsAddressesTheConnectionTableSaysNothing() {
        let table = CommandResult(status: 0, stdout: Data(Fixtures.lsofEstablishedOldCable.utf8))
        let addresses = CommandResult(status: 0, stdout: Data(Fixtures.ifconfig.utf8))
        let tree = CommandResult(status: 0, stdout: Data(Fixtures.ioregNetworkTree.utf8))
        func facts(_ established: CommandResult, _ ifconfig: CommandResult) -> LinkFacts {
            PhonesModule.linkFacts(established: established, ifconfig: ifconfig, tree: tree, usb: [.iPhone], usbText: "", rules: .standard)
        }
        #expect(facts(table, addresses).established != nil)
        #expect(facts(table, addresses).cableInterfaces == [.iPhone: ["en9", "en14"], .iPad: ["en17"]])
        // A failed, slow or silent ifconfig: the list decides, as with a failed lsof.
        #expect(facts(table, CommandResult(status: 1)).established == nil)
        #expect(facts(table, CommandResult(status: -1, timedOut: true)).established == nil)
        #expect(facts(table, CommandResult(status: 0)).established == nil)
        #expect(facts(CommandResult(status: -1, timedOut: true), addresses).established == nil)
    }

    @Test func saysWhatToDoWhenTheLaunchFails() {
        #expect(PhonesLogic.connectError(devicectl: Fixtures.launchErrorLocked) == "The phone is locked. Unlock it, then try again.")
        #expect(PhonesLogic.connectError(devicectl: Fixtures.launchErrorNotFound).contains("Mac's Wi‑Fi"))
        #expect(PhonesLogic.connectError(devicectl: Fixtures.launchErrorOther) == "The app wouldn't start on the phone. Open it by hand, then try again.")
        #expect(PhonesLogic.connectError(devicectl: "ERROR: application not installed").contains("isn't on the phone"))
        #expect(PhonesLogic.connectError(devicectl: "The operation timed out").contains("too long"))
    }

    @Test func androidSaysWhatToDoWhenAdbFails() {
        #expect(PhonesLogic.connectError(adb: Fixtures.adbErrorUnauthorized).contains("USB debugging"))
        #expect(PhonesLogic.connectError(adb: Fixtures.adbErrorNotFound).contains("check the cable"))
        #expect(PhonesLogic.connectError(adb: "something else") == PhonesLogic.connectFailed)
    }

    @Test func theToolsOwnLineIsKeptApart() {
        #expect(PhonesLogic.rawError("\n" + Fixtures.launchErrorOther + "\n") == "ERROR: something odd (com.apple.dt.CoreDeviceError error 1.)")
        #expect(PhonesLogic.rawError("") == nil)
        #expect(PhonesLogic.rawError("first\nsecond") == "first")
        #expect(PhonesLogic.rawError("/Users/x/ios/Foo/Bar.swift:12:5: error: cannot find type Baz") == "Bar.swift:12:5: error: cannot find type Baz")
        #expect(PhonesLogic.rawError(String(repeating: "x", count: 200))?.count == 158)
    }

    @Test func theCardsWordsKeepToNichesCopyRules() {
        let copy = [
            PhonesLogic.connectTimedOut, PhonesLogic.connectFailed,
            PhonesLogic.connectError(devicectl: "locked"), PhonesLogic.connectError(devicectl: "not found"),
            PhonesLogic.connectError(devicectl: "not installed"), PhonesLogic.connectError(devicectl: "timed out"),
            PhonesLogic.connectError(adb: "unauthorized"), PhonesLogic.connectError(adb: "offline"),
        ]
        for line in copy {
            let words = line.lowercased().split { !$0.isLetter && $0 != "'" }
            #expect(!words.contains { ["you", "your", "we", "our"].contains(String($0)) }, "\(line)")
            #expect(!line.contains("!"))
        }
    }

    /// `lsof` as it was with a Simulator, an iPad on Wi‑Fi, an Android phone through adb, an iPhone on a second server,
    /// Niche itself and another program all connected: the connections no phone holds are the Simulator's and that
    /// program's, each once, not Niche's, not the server's end of them, and adb's only while it has an emulator.
    @Test func theConnectionsNoPhoneHoldsAreAnotherAppsOnly() {
        let lsof = """
            COMMAND     PID         USER   FD   TYPE             DEVICE SIZE/OFF NODE NAME
            node      25550 dev            21u  IPv6 0x8fb7bbcc811c02c6      0t0  TCP [::1]:8081->[::1]:62378 (ESTABLISHED)
            node      25550 dev            49u  IPv6 0xf7e12ffdd088fea1      0t0  TCP 127.0.0.1:8081->127.0.0.1:59859 (ESTABLISHED)
            node      25550 dev            51u  IPv6 0x3d04e587f5bc4179      0t0  TCP [fe80:e::c91:98cd:928c:989d]:8081->[fe80:e::897:aa33:508c:de3b]:55037 (ESTABLISHED)
            node      25550 dev            53u  IPv6  0x8b29e21a25f896c      0t0  TCP [fe80:e::c91:98cd:928c:989d]:8081->[fe80:e::897:aa33:508c:de3b]:55038 (ESTABLISHED)
            node      25550 dev            54u  IPv6 0x33c4afb4300a0e9f      0t0  TCP 127.0.0.1:8081->127.0.0.1:57008 (ESTABLISHED)
            node      25550 dev            56u  IPv6 0x54665d773c8680de      0t0  TCP 127.0.0.1:8081->127.0.0.1:57263 (ESTABLISHED)
            node      25550 dev            57u  IPv6 0x78ddbe3e674d2045      0t0  TCP [::1]:8081->[::1]:63577 (ESTABLISHED)
            node      25550 dev            58u  IPv6 0xb1d9e46a97821226      0t0  TCP [::1]:8081->[::1]:63573 (ESTABLISHED)
            adb       50158 dev            12u  IPv4 0x9179ac65a48dee85      0t0  TCP 127.0.0.1:57008->127.0.0.1:8081 (ESTABLISHED)
            adb       50158 dev            13u  IPv4 0xd232649ac82c6f0a      0t0  TCP 127.0.0.1:57263->127.0.0.1:8081 (ESTABLISHED)
            node      55467 dev            12u  IPv4 0xb9c62dde5005eef3      0t0  TCP 127.0.0.1:59859->127.0.0.1:8081 (ESTABLISHED)
            node      69403 dev            16u  IPv6 0xea07ba905910916b      0t0  TCP [::1]:8082->[::1]:62377 (ESTABLISHED)
            node      69403 dev            45u  IPv6 0x270bfbec0b5219a8      0t0  TCP [fe80:e::c91:98cd:928c:989d]:8082->[fe80:e::18b2:be2d:cd11:cccf]:61482 (ESTABLISHED)
            node      69403 dev            47u  IPv6 0xbf70da81dc41f70f      0t0  TCP [fe80:e::c91:98cd:928c:989d]:8082->[fe80:e::18b2:be2d:cd11:cccf]:61483 (ESTABLISHED)
            node      69403 dev            49u  IPv6 0xf41ccb5b74296533      0t0  TCP [fe80:e::c91:98cd:928c:989d]:8082->[fe80:e::18b2:be2d:cd11:cccf]:61486 (ESTABLISHED)
            Niche     88799 dev             4u  IPv6 0xfc6fc34b2253bd06      0t0  TCP [::1]:62377->[::1]:8082 (ESTABLISHED)
            Niche     88799 dev             8u  IPv6 0x3947efe90e22998b      0t0  TCP [::1]:62378->[::1]:8081 (ESTABLISHED)
            PhoenixPr 94379 dev            21u  IPv6 0x741e87f7c5f90744      0t0  TCP [::1]:63577->[::1]:8081 (ESTABLISHED)
            PhoenixPr 94379 dev            22u  IPv6 0x741e87f7c5f90744      0t0  TCP [::1]:63577->[::1]:8081 (ESTABLISHED)
            PhoenixPr 94379 dev            23u  IPv6 0xb72aada01d93aab9      0t0  TCP [::1]:63573->[::1]:8081 (ESTABLISHED)
            PhoenixPr 94379 dev            24u  IPv6 0xb72aada01d93aab9      0t0  TCP [::1]:63573->[::1]:8081 (ESTABLISHED)
            """
        let addresses = MacAddresses(byAddress: ["fe80::c91:98cd:928c:989d": "en0", "192.168.1.98": "en0"], byScope: [14: "en0"])
        let iPad: Set<String> = ["en0 [fe80:e::897:aa33:508c:de3b]:55037", "en0 [fe80:e::897:aa33:508c:de3b]:55038"]
        let iPhone: Set<String> = ["en0 [fe80:e::18b2:be2d:cd11:cccf]:61482", "en0 [fe80:e::18b2:be2d:cd11:cccf]:61483",
                                   "en0 [fe80:e::18b2:be2d:cd11:cccf]:61486"]
        let others: Set<String> = ["local PhoenixPr [::1]:63573", "local PhoenixPr [::1]:63577", "local node 127.0.0.1:59859"]
        func foreign(owned: [Int: Set<String>], countAdb: Bool = false) -> [Int: Set<String>] {
            PhonesLogic.foreign(established: lsof, ports: [8081, 8082], addresses: addresses, owned: owned, ownPid: 88799, countAdb: countAdb)
        }
        #expect(foreign(owned: [8081: iPad, 8082: iPhone]) == [8081: others])
        #expect(foreign(owned: [8081: iPad, 8082: iPhone], countAdb: true)
            == [8081: others.union(["local adb 127.0.0.1:57008", "local adb 127.0.0.1:57263"])])
        // The iPad's not counted as a phone's: its connections are another device's.
        #expect(foreign(owned: [8082: iPhone]) == [8081: others.union(iPad)])
    }
}
