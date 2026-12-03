import Foundation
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

    @Test func anIPv6ConnectionWhoseAddressTheMacNoLongerHasIsDead() {
        let changed = PhonesLogic.macAddresses(ifconfig: Fixtures.ifconfig.replacingOccurrences(of: "fe80::4a2:61f0:b3e7:12c5", with: "fe80::aaaa:bbbb:cccc:dddd"))
        #expect(PhonesLogic.serverLinks(established: Fixtures.lsofEstablishedByName, addresses: changed, cableInterfaces: cable)
            == ServerLinks(cable: false, wifi: false))
    }

    @Test func liveOnAPortWhileAConnectionToItIsAlive() {
        let iPhone = Phone(name: "Åsa's iPhone", kind: .iPhone, id: "u1", link: .cable)
        let byPort = [8081: PhonesLogic.targets(metroJSON: Data(Fixtures.metroList.utf8))]
        func port(_ phone: Phone = iPhone, established: String?, usb: Set<PhoneKind> = [.iPhone]) -> Int? {
            PhonesLogic.livePort(of: phone, targetsByPort: byPort, known: [:], established: established, addresses: mine,
                                 cableInterfaces: cable, usb: usb)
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
                                     established: "", addresses: mine, cableInterfaces: cable, usb: []) == 8082)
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
}
