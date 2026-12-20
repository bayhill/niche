import Foundation
import NotchCore
import Testing
@testable import PhonesModule

// Ported from build-watch's tests/device.test.ts: reading what the tools print.

@Suite("Phones logic: reading the tools")
struct LogicReadersTests {
    /// The app one folder up, only from an ios or android folder: what a dev server started there misses.
    @Test func appAboveANativeFolder() {
        let apps = ["/w/harbour-app": "harbour-app"]
        let read: (String) -> String? = { apps[$0] }
        #expect(PhonesLogic.appAbove("/w/harbour-app/ios", readProject: read) == "harbour-app")
        #expect(PhonesLogic.appAbove("/w/harbour-app/android/", readProject: read) == "harbour-app")
        #expect(PhonesLogic.appAbove("/w/harbour-app/src", readProject: read) == nil)
        #expect(PhonesLogic.appAbove("/w/other/ios", readProject: read) == nil)
    }

    @Test func readsTheRealPhonesAndTabletsFromDevicectlNotTheSimulators() {
        let devices = PhonesLogic.appleDevices(devicectlTable: Fixtures.devicectlList)
        #expect(devices == [
            AppleDevice(name: "Åsa's iPhone", udid: "00008130-0019A4E23C58802E", kind: .iPhone, state: "connected", model: "iPhone15,4"),
            AppleDevice(name: "iPad", udid: "00008103-000E35D80C61001E", kind: .iPad, state: "unavailable", model: "iPad14,5"),
        ])
        #expect(devices.map(PhonesLogic.isReachable) == [true, false])

        let paired = PhonesLogic.appleDevices(devicectlTable: Fixtures.devicectlList.replacingOccurrences(of: "connected  ", with: "available (paired)"))
        #expect(paired.first?.state == "available (paired)")
        #expect(paired.first.map(PhonesLogic.isReachable) == true)
        #expect(PhonesLogic.appleDevices(devicectlTable: "").isEmpty)
    }

    @Test func readsAdbUnauthorizedAndOfflineIncluded() {
        #expect(PhonesLogic.androidDevices(adbList: Fixtures.adbDevices) == [
            AndroidDevice(serial: "RF8T1", model: "SM S911B", state: "device", isUSB: true),
            AndroidDevice(serial: "10.10.100.5:5555", model: "10.10.100.5:5555", state: "device", isUSB: false),
            // The plugin dropped this one; Niche lists it as off.
            AndroidDevice(serial: "X", model: "X", state: "offline", isUSB: true),
        ])
        let unauthorized = "* daemon started successfully\nList of devices attached\nRF8T1 unauthorized usb:1-1 transport_id:2\n\n"
        #expect(PhonesLogic.androidDevices(adbList: unauthorized) == [
            AndroidDevice(serial: "RF8T1", model: "RF8T1", state: "unauthorized", isUSB: true),
        ])
        #expect(PhonesLogic.androidDevices(adbList: "List of devices attached\n\n").isEmpty)
        #expect(PhonesLogic.androidDevices(adbList: "List of devices attached\nemulator-5554 device product:sdk model:sdk_gphone64 device:emu64a\n").isEmpty)
    }

    @Test func readsAPhonePairedByWirelessDebuggingAsOnWiFi() {
        // Made-up serials: adb lists a phone it found by mDNS by its service name, with no colon in it.
        let list = "List of devices attached\n"
            + "adb-TEST0001-AbCdEf._adb-tls-connect._tcp device product:x model:Pixel_8 device:y transport_id:3\n"
            + "adb-TEST0002-GhIjKl._adb._tcp device model:Pixel_7\n"
            + "TEST0003 device usb:1-1 model:Galaxy_Tab\n"
            + "192.0.2.10:5555 device model:Pixel_6\n\n"
        #expect(PhonesLogic.androidDevices(adbList: list).map { "\($0.model) \($0.isUSB ? "cable" : "wifi")" } == [
            "Pixel 8 wifi", "Pixel 7 wifi", "Galaxy Tab cable", "Pixel 6 wifi",
        ])
        #expect(PhonesLogic.isWiFiSerial("adb-TEST0001-AbCdEf._adb-tls-connect._tcp"))
        #expect(PhonesLogic.isWiFiSerial("adb-TEST0001-AbCdEf._adb-tls-connect._tcp."))
        // A cable's serial that merely mentions adb is still a cable's.
        #expect(!PhonesLogic.isWiFiSerial("TEST0003"))
        #expect(!PhonesLogic.isWiFiSerial("adb-TEST0004"))
    }

    @Test func tellsAnAndroidTabletFromAPhone() {
        #expect(PhonesLogic.isTablet(characteristics: "tablet\n"))
        #expect(PhonesLogic.isTablet(characteristics: "tablet,nosdcard"))
        #expect(PhonesLogic.isTablet(characteristics: "nosdcard, tablet"))
        #expect(!PhonesLogic.isTablet(characteristics: "default\n"))
        #expect(!PhonesLogic.isTablet(characteristics: "nosdcard"))
        #expect(!PhonesLogic.isTablet(characteristics: ""))
    }

    @Test func seesAPluggedInIPhoneOnUSB() {
        #expect(PhonesLogic.usbKinds(ioreg: Fixtures.ioregUSB) == [.iPhone])
        #expect(PhonesLogic.usbKinds(ioreg: #""USB Product Name" = "4-Port USB 3.0 Hub""#).isEmpty)
        #expect(PhonesLogic.usbKinds(ioreg: #""USB Product Name" = "iPad""#) == [.iPad])
    }

    @Test func findsEveryAppServerFrom8081Up() {
        #expect(PhonesLogic.listeners(lsof: Fixtures.lsofListen) == [
            Listener(port: 8081, pid: 9465), Listener(port: 8082, pid: 7001),
        ])
        // One per port, the first; 8100 is out of range.
        let twice = "node 1 alex 15u IPv6 0x1 0t0 TCP *:8083 (LISTEN)\nnode 2 alex 16u IPv4 0x2 0t0 TCP 127.0.0.1:8083 (LISTEN)\nnode 3 alex 1u IPv4 0x3 0t0 TCP *:8100 (LISTEN)\n"
        #expect(PhonesLogic.listeners(lsof: twice) == [Listener(port: 8083, pid: 1)])
    }

    /// Metro's `/events`, shaped as Phoenix's server sent them: a build's platform comes with its start, and its end
    /// says it is built. A failed build, a source map, the app's logs and anything else say nothing.
    @Test func metroEventsSayWhichPlatformWasBuilt() {
        var started: [String: HeardBuild] = [:]
        let start = Date(timeIntervalSinceReferenceDate: 1000)
        func read(_ json: String, at: Date = start.addingTimeInterval(5)) -> String? {
            PhonesLogic.builtPlatform(Data(json.utf8), at: at, started: &started)?.platform
        }
        let ios = #"{"buildID":"d","bundleDetails":{"bundleType":"bundle","customResolverOptions":{},"customTransformOptions":{},"#
            + #""dev":true,"entryFile":"/w/app/index.js","minify":false,"platform":"ios"},"isPrefetch":false,"type":"bundle_build_started"}"#
        #expect(read(ios, at: start) == nil)
        // When it started is kept to its end: the app that asked for it opens its connections then.
        #expect(PhonesLogic.builtPlatform(Data(#"{"buildID":"d","type":"bundle_build_done"}"#.utf8), at: start.addingTimeInterval(9), started: &started)
            == HeardBuild(platform: "ios", startedAt: start, entryFile: "/w/app/index.js"))
        #expect(read(ios, at: start) == nil)
        #expect(read(#"{"buildID":"d","type":"bundle_build_done"}"#) == "ios")
        #expect(read(#"{"buildID":"d","type":"bundle_build_done"}"#) == nil)
        #expect(read(#"{"buildID":"e","bundleDetails":{"bundleType":"bundle","platform":"android"},"type":"bundle_build_started"}"#) == nil)
        #expect(read(#"{"buildID":"e","type":"bundle_build_failed"}"#) == nil)
        #expect(read(#"{"buildID":"e","type":"bundle_build_done"}"#) == nil)
        #expect(read(#"{"buildID":"f","bundleDetails":{"bundleType":"map","platform":"ios"},"type":"bundle_build_started"}"#) == nil)
        #expect(read(#"{"buildID":"f","type":"bundle_build_done"}"#) == nil)
        // Metro warming up a bundle no app asked for: not a load.
        #expect(read(#"{"buildID":"g","bundleDetails":{"bundleType":"bundle","platform":"ios"},"isPrefetch":true,"type":"bundle_build_started"}"#) == nil)
        #expect(read(#"{"buildID":"g","type":"bundle_build_done"}"#) == nil)
        #expect(read(#"{"type":"client_log","level":"log","data":["hello"]}"#) == nil)
        #expect(read("not json") == nil && started.isEmpty)
    }

    /// A build's file says whether it is an app's main bundle: at the top of the server's folder, or in `node_modules`
    /// (Expo's entry, hoisted or not). One deeper in the folder is a part loaded later. Outside it, or without the
    /// folder, it can't be told.
    @Test func anEntryFileAtTheTopOrInNodeModulesIsTheMainBundle() {
        #expect(PhonesLogic.isMainEntry("/w/app/index.js", folder: "/w/app"))
        #expect(PhonesLogic.isMainEntry("/w/app/index.js", folder: "/w/app/"))
        #expect(PhonesLogic.isMainEntry("./index.ts", folder: "/w/app"))
        #expect(PhonesLogic.isMainEntry("/w/app/node_modules/expo-router/entry.js", folder: "/w/app"))
        #expect(PhonesLogic.isMainEntry("/w/node_modules/expo/AppEntry.js", folder: "/w/app"))
        #expect(!PhonesLogic.isMainEntry("/w/app/src/screens/Settings.tsx", folder: "/w/app"))
        #expect(!PhonesLogic.isMainEntry("src/screens/Settings.tsx", folder: "/w/app"))
        #expect(PhonesLogic.isMainEntry("/w/shared/Lazy.tsx", folder: "/w/app"))
        #expect(PhonesLogic.isMainEntry("/w/app/src/screens/Settings.tsx", folder: nil))
    }

    @Test func aRealIPhoneReportsItselfAsIPhoneToTheAppServer() {
        #expect(PhonesLogic.targets(metroJSON: Data(Fixtures.metroList.utf8)) == [
            MetroTarget(name: "iPhone Duo", id: "sim", pages: ["sim-1", "sim-2"]),
            MetroTarget(name: "iPhone", id: "abc", pages: ["abc-1", "abc-2"]),
        ])
        #expect(PhonesLogic.targets(metroJSON: Data("not json".utf8)).isEmpty)
        #expect(PhonesLogic.targets(metroJSON: Data(#"{"deviceName":"iPhone"}"#.utf8)).isEmpty)
        // No id at all: the name stands in.
        #expect(PhonesLogic.targets(metroJSON: Data(#"[{"deviceName":"iPad"},{"id":"x-1"}]"#.utf8)) == [MetroTarget(name: "iPad", id: "iPad")])
    }

    @Test func androidFindsTheAppByTheProjectsName() {
        #expect(PhonesLogic.androidPackage(pmList: Fixtures.adbPackageList, projectName: "harbour-app") == "com.example.harbourapp")
        #expect(PhonesLogic.androidPackage(pmList: Fixtures.adbPackageList, projectName: "something-else") == nil)
        #expect(PhonesLogic.androidPackage(pmList: Fixtures.adbPackageList, projectName: "") == nil)
        #expect(PhonesLogic.androidPackage(pmList: Fixtures.adbPackageList, projectName: "@acme/harbour-app") == "com.example.harbourapp")
    }

    @Test func findsTheProjectsAppAmongThePhonesAppsByTheProjectsName() {
        let apps = Data(Fixtures.devicectlApps.utf8)
        #expect(PhonesLogic.appleBundleID(appsJSON: apps, projectName: "harbour-app") == "harbourApp")
        #expect(PhonesLogic.appleBundleID(appsJSON: apps, projectName: "@acme/maps") == "com.apple.x")
        #expect(PhonesLogic.appleBundleID(appsJSON: apps, projectName: "something-else") == nil)
        #expect(PhonesLogic.appleBundleID(appsJSON: apps, projectName: "") == nil)
        // devicectl nests the list under `result`: the text is read the same.
        let nested = Data(#"{"info":{"outcome":"success"},"result":\#(Fixtures.devicectlApps)}"#.utf8)
        #expect(PhonesLogic.appleBundleID(appsJSON: nested, projectName: "harbour-app") == "harbourApp")
    }

    @Test func aReleaseCopyOnAndroidIsToldApartFromADebugBuild() {
        #expect(PhonesLogic.isReleaseCopy(dumpsys: Fixtures.dumpsysRelease))
        #expect(!PhonesLogic.isReleaseCopy(dumpsys: Fixtures.dumpsysDebug))
        #expect(!PhonesLogic.isReleaseCopy(dumpsys: Fixtures.dumpsysMissing))
    }

    @Test func aFailedDevicectlSaysWhetherXcodeIsMissing() {
        // The command line tools alone, no developer folder at all, and xcrun not starting.
        let noTool = #"xcrun: error: unable to find utility "devicectl", not a developer tool or in PATH"#
        #expect(PhonesLogic.xcodeIsMissing(status: 72, stderr: noTool, timedOut: false))
        #expect(PhonesLogic.xcodeIsMissing(status: 1, stderr: "xcode-select: note: No developer tools were found.", timedOut: false))
        #expect(PhonesLogic.xcodeIsMissing(status: -1, stderr: "", timedOut: false))
        // An answer, a slow one, and a failure of devicectl's own are not a missing Xcode.
        #expect(!PhonesLogic.xcodeIsMissing(status: 0, stderr: "", timedOut: false))
        #expect(!PhonesLogic.xcodeIsMissing(status: 72, stderr: noTool, timedOut: true))
        #expect(!PhonesLogic.xcodeIsMissing(status: 1, stderr: "ERROR: The operation couldn't be completed.", timedOut: false))
    }
}

@Suite("Phones logic: what adb says of an Android app")
struct AndroidCheckTests {
    @Test func readsTheMacsSideOfEachReverse() {
        let list = "UsbFfs tcp:8081 tcp:8082\nhost-19 tcp:8083 tcp:8083\n"
        #expect(PhonesLogic.reversedPorts(adbReverseList: list) == [8082, 8083])
        #expect(PhonesLogic.reversedPorts(adbReverseList: "").isEmpty)
    }

    @Test func anAppRunsWhenItHasAPidAndDoesNotOnlyWhenPidofSaysSoPlainly() {
        func result(_ status: Int32, _ out: String = "", err: String = "", timedOut: Bool = false) -> CommandResult {
            CommandResult(status: status, stdout: Data(out.utf8), stderr: Data(err.utf8), timedOut: timedOut)
        }
        #expect(PhonesLogic.isRunning(pidof: result(0, "12345\n")) == true)
        #expect(PhonesLogic.isRunning(pidof: result(0, "12345 12399\n")) == true)
        #expect(PhonesLogic.isRunning(pidof: result(1)) == false)
        // Not known: a phone without pidof, an adb that drops the status, a slow phone, a device gone.
        #expect(PhonesLogic.isRunning(pidof: result(127, err: "/system/bin/sh: pidof: not found")) == nil)
        #expect(PhonesLogic.isRunning(pidof: result(0)) == nil)
        #expect(PhonesLogic.isRunning(pidof: result(-1, timedOut: true)) == nil)
        #expect(PhonesLogic.isRunning(pidof: result(1, err: "error: device 'RF8T1' not found")) == nil)
    }

    @Test func onlyAnAnsweredCheckMakesAnAppNotLive() {
        #expect(PhonesLogic.androidLivePorts([8081, 8082], reversed: [8082], running: true) == [8082])
        #expect(PhonesLogic.androidLivePorts([8081], reversed: [], running: nil) == [])
        #expect(PhonesLogic.androidLivePorts([8081], reversed: nil, running: nil) == [8081])
        #expect(PhonesLogic.androidLivePorts([8081], reversed: [8081], running: false) == [])
        #expect(PhonesLogic.androidLivePorts([8081], reversed: nil, running: false) == [])
    }
}
