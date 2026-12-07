import Foundation
import NotchCore
import NotchCoreTesting
import Testing
@testable import PhonesModule

/// A device row's menu on the tab: Hide for every device, Disconnect for an Android device on adb over Wi‑Fi.
@Suite("Phones: the device menu")
@MainActor
struct PhonesDeviceMenuTests {
    private let iPad = Phone(name: "Spare iPad", kind: .iPad, id: "U2", link: .off)
    private let pixel = Phone(name: "Pixel 8", kind: .android, id: "10.10.100.5:5555", link: .wifi)
    private let tablet = Phone(name: "Galaxy Tab", kind: .android, id: "RF8T1", link: .cable)
    private let iPhone = Phone(name: "Test iPhone", kind: .iPhone, id: "U1", link: .wifi)

    private func rig() throws -> Rig {
        let rig = try Rig()
        rig.module.loadHidden(from: rig.env.settings)
        return rig
    }

    private func with(_ phone: Phone, link: PhoneLink) -> Phone {
        var phone = phone
        phone.link = link
        return phone
    }

    @Test func everyDeviceCanBeHiddenAndOnlyAndroidOverWiFiDisconnected() {
        let snapshot = Snapshot(phones: [iPad, pixel, tablet, iPhone], checkedAt: Date())
        let page = PhonesPageModel(snapshot: snapshot, connects: [:], asked: [:], dismissed: [], now: Date(), rules: .standard)
        let menus = Dictionary(uniqueKeysWithValues: (page.connected + page.outOfReach).map { ($0.title, $0.deviceMenu.map(\.title)) })
        #expect(menus == [
            "Spare iPad": [PhonesCopy.hide], "Pixel 8": [PhonesCopy.hide, PhonesCopy.disconnect],
            "Galaxy Tab": [PhonesCopy.hide], "Test iPhone": [PhonesCopy.hide],
        ])
        #expect(page.connected.first { $0.title == "Pixel 8" }?.deviceMenu.map(\.action)
            == [.hide(phoneID: pixel.id), .disconnect(phoneID: pixel.id)])
    }

    @Test func aHiddenDeviceIsListedAgainOnceItComesBackIntoReach() throws {
        let rig = try rig(); defer { rig.cleanUp() }
        let module = rig.module
        module.apply(phones: [iPad, pixel], macName: nil)
        module.perform(.hide(phoneID: iPad.id))
        // Off the tab, its count and Settings' list; the rest stays.
        #expect(module.page.outOfReach.isEmpty)
        #expect(module.page.connected.map(\.title) == ["Pixel 8"] && module.page.phoneCount == "1 device")
        #expect(rig.env.settings.get(PhonesModule.hiddenKey) == [iPad.id])
        // Still out of reach: still hidden.
        module.apply(phones: [iPad, pixel], macName: nil)
        #expect(module.hiddenPhones == [iPad.id])
        // In reach again: listed, and forgotten.
        module.apply(phones: [with(iPad, link: .cable), pixel], macName: nil)
        #expect(module.hiddenPhones.isEmpty && rig.env.settings.get(PhonesModule.hiddenKey).isEmpty)
        #expect(module.page.connected.map(\.title) == ["Spare iPad", "Pixel 8"])
    }

    @Test func aDeviceHiddenWhileConnectedStaysHiddenUntilItHasGoneAndComeBack() throws {
        let rig = try rig(); defer { rig.cleanUp() }
        let module = rig.module
        module.apply(phones: [pixel], macName: nil)
        module.perform(.hide(phoneID: pixel.id))
        // Off the tab and Home alike.
        #expect(module.page.connected.isEmpty && module.card.rows.isEmpty && !module.hasHomeContent)
        module.apply(phones: [pixel], macName: nil)
        #expect(module.hiddenPhones == [pixel.id])
        // Gone from adb's list, then back.
        module.apply(phones: [], macName: nil)
        #expect(module.hiddenPhones == [pixel.id])
        module.apply(phones: [pixel], macName: nil)
        #expect(module.hiddenPhones.isEmpty && module.page.connected.map(\.title) == ["Pixel 8"])
    }

    @Test func aDeviceHiddenWhileAwayComesBackEvenIfNicheWasNotRunning() throws {
        let rig = try rig(); defer { rig.cleanUp() }
        rig.module.apply(phones: [iPad], macName: nil)
        rig.module.perform(.hide(phoneID: iPad.id))
        // Niche quits; the iPad is plugged in meanwhile; the next launch reads it from Settings.
        let next = try Rig(); defer { next.cleanUp() }
        next.module.loadHidden(from: rig.env.settings)
        #expect(next.module.hiddenPhones == [iPad.id])
        next.module.apply(phones: [with(iPad, link: .cable)], macName: nil)
        #expect(next.module.hiddenPhones.isEmpty && next.module.page.connected.map(\.title) == ["Spare iPad"])
    }

    @Test func aDeviceHiddenWhileConnectedStaysHiddenAcrossALaunch() throws {
        let rig = try rig(); defer { rig.cleanUp() }
        rig.module.apply(phones: [pixel, iPad], macName: nil)
        rig.module.perform(.hide(phoneID: pixel.id))
        rig.module.perform(.hide(phoneID: iPad.id))
        let next = try Rig(); defer { next.cleanUp() }
        next.module.loadHidden(from: rig.env.settings)
        // Still connected at launch: still hidden. The iPad, away when hidden and still away, too.
        next.module.apply(phones: [pixel, iPad], macName: nil)
        #expect(next.module.hiddenPhones == [pixel.id, iPad.id])
        // Show Hidden Devices, in Settings, lists them all again.
        next.module.showHiddenPhones()
        #expect(next.module.hiddenPhones.isEmpty && rig.env.settings.get(PhonesModule.hiddenKey).isEmpty)
        #expect(rig.env.settings.get(PhonesModule.hiddenUntilGoneKey).isEmpty)
        #expect(next.module.page.connected.count == 1 && next.module.page.outOfReach.count == 1)
    }

    @Test func disconnectEndsAdbsWiFiConnectionThenReadsAgain() async throws {
        let tools = Tools()
        tools.answer("adb devices -l", "List of devices attached\nRF8T1 device usb:1-1 model:Galaxy_Tab\n\n")
        let rig = try Rig(tools: tools); defer { rig.cleanUp() }
        rig.module.snapshot = Snapshot(phones: [pixel, tablet, iPhone], checkedAt: rig.clock.now)
        // A cable, or an iPhone, has no adb Wi‑Fi connection to end: nothing runs.
        rig.module.perform(.disconnect(phoneID: tablet.id))
        rig.module.perform(.disconnect(phoneID: iPhone.id))
        rig.module.perform(.disconnect(phoneID: pixel.id))
        await waitFor { !rig.module.snapshot.phones.contains { $0.id == pixel.id } }
        #expect(tools.lines("adb disconnect") == ["adb disconnect 10.10.100.5:5555"])
        // Read again at once: the device has left adb's list, and so the tab's.
        #expect(tools.lines("adb devices").count == 1)
        #expect(rig.module.snapshot.phones.map(\.id) == ["RF8T1"])
    }

    @Test func aPhonePairedByWirelessDebuggingCanBeDisconnectedByItsMDNSName() async throws {
        // A made-up serial, shaped like the name adb gives a phone it found by mDNS.
        let serial = "adb-TEST0001-AbCdEf._adb-tls-connect._tcp"
        let tools = Tools()
        tools.answer("adb devices -l", "List of devices attached\n\(serial) device model:Pixel_8\n\n")
        let rig = try Rig(tools: tools); defer { rig.cleanUp() }
        await rig.module.refreshDevices()
        let phone = try #require(rig.module.snapshot.phones.first { $0.id == serial })
        #expect(phone.link == .wifi)
        let page = PhonesPageModel(snapshot: rig.module.snapshot, connects: [:], asked: [:], dismissed: [], now: Date(), rules: .standard)
        #expect(page.connected.first { $0.title == "Pixel 8" }?.deviceMenu.map(\.action)
            == [.hide(phoneID: serial), .disconnect(phoneID: serial)])

        tools.answer("adb devices -l", "List of devices attached\n\n")
        rig.module.perform(.disconnect(phoneID: serial))
        await waitFor { !rig.module.snapshot.phones.contains { $0.id == serial } }
        // The name goes to adb as one argument, as it came.
        #expect(tools.lines("adb disconnect") == ["adb disconnect \(serial)"])
    }

    @Test func aRefusedDisconnectStillReadsAgain() async throws {
        let tools = Tools()
        tools.fail("adb disconnect", stderr: "error: no such device '10.10.100.5:5555'")
        tools.answer("adb devices -l", "List of devices attached\n10.10.100.5:5555 device\n\n")
        let rig = try Rig(tools: tools); defer { rig.cleanUp() }
        rig.module.snapshot = Snapshot(phones: [pixel], checkedAt: rig.clock.now)
        rig.module.perform(.disconnect(phoneID: pixel.id))
        await waitFor { !tools.lines("adb devices").isEmpty && rig.module.actionTasks.isEmpty }
        #expect(tools.lines("adb disconnect").count == 1)
        // The next reading shows it as it is: still there, over Wi‑Fi.
        #expect(rig.module.snapshot.phones.map(\.link) == [.wifi])
    }
}
