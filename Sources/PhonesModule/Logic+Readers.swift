import Foundation
import NotchCore

// Reading what the tools print. Ports of register.tsx's `iosDevices`, `androidDevices`, `usbKinds`, `serverPorts`,
// `liveTargets`, `androidPackage`, `appBundleId` and `isReleaseCopy`.

extension PhonesLogic {
    /// The ports an app server may listen on: each session can run its own, from 8081 up.
    public static let serverPortRange = 8081...8099

    /// adb's states for a device it lists; anything else on a line (the header, daemon notes) is not a device.
    static let adbStates = ["device", "unauthorized", "offline"]

    /// `iosDevices`. Keeps devicectl's state as printed; `isReachable(_:)` reads it.
    nonisolated static func readAppleDevices(_ table: String) -> [AppleDevice] {
        let row = #"^(.+?)\s{2,}(?:\S+\s+)?([0-9A-Fa-f-]{20,}) \(UDID\)\s+(.+?)\s{2,}(.+?)\s{2,}physical\s*$"#
        return TextPattern.lines(table).compactMap { line in
            guard let m = TextPattern.first(row, in: line) else { return nil }
            let model = m[4] ?? ""
            return AppleDevice(
                name: (m[1] ?? "").trimmingCharacters(in: .whitespaces),
                udid: m[2] ?? "",
                kind: model.hasPrefix("iPad") ? .iPad : .iPhone,
                state: m[3] ?? "",
                model: TextPattern.first(#"\(([A-Za-z]+\d+,\d+)\)\s*$"#, in: model)?[1]
            )
        }
    }

    /// Whether devicectl reaches a device now: its state starts with "connected" or "available" ("available
    /// (paired)"), never "unavailable".
    public nonisolated static func isReachable(_ device: AppleDevice) -> Bool {
        device.state.hasPrefix("connected") || device.state.hasPrefix("available")
    }

    /// Whether a failed `xcrun devicectl` says Xcode is not there, rather than that it was slow or had nothing to
    /// list: xcrun could not be started, or it found no such tool (the command line tools alone have no devicectl),
    /// or no developer folder at all.
    public nonisolated static func xcodeIsMissing(status: Int32, stderr: String, timedOut: Bool) -> Bool {
        guard !timedOut, status != 0 else { return false }
        return status == -1
            || TextPattern.matches("unable to find utility|xcode-select|developer tools", stderr, options: .caseInsensitive)
    }

    /// `androidDevices`, widened to unauthorized and offline devices, which the plugin dropped, and without emulators,
    /// which it kept.
    nonisolated static func readAndroidDevices(_ list: String) -> [AndroidDevice] {
        let row = #"^(\S+)\s+("# + adbStates.joined(separator: "|") + #")\b(.*)$"#
        return TextPattern.lines(list).compactMap { line in
            guard let m = TextPattern.first(row, in: line), let serial = m[1], let state = m[2],
                  !serial.hasPrefix("emulator-")  // Emulators are never listed (`Phone`).
            else { return nil }
            let model = TextPattern.first(#"model:(\S+)"#, in: m[3] ?? "")?[1]?.replacingOccurrences(of: "_", with: " ")
            return AndroidDevice(serial: serial, model: model ?? serial, state: state, isUSB: !isWiFiSerial(serial))
        }
    }

    /// How many devices `adb devices -l` lists, in any state, emulators included.
    nonisolated static func adbDeviceCount(_ list: String) -> Int {
        let row = #"^(\S+)\s+("# + adbStates.joined(separator: "|") + #")\b"#
        return TextPattern.lines(list).filter { TextPattern.matches(row, $0) }.count
    }

    /// The React Native app one folder up, when `folder` is that app's `ios` or `android` folder: Metro started there
    /// finds the app above it, but its code may not build from there. `nil` for any other folder.
    nonisolated static func appAbove(_ folder: String, readProject: (String) -> String?) -> String? {
        let url = URL(filePath: folder, directoryHint: .isDirectory).standardized
        guard ["ios", "android"].contains(url.lastPathComponent) else { return nil }
        return readProject(url.deletingLastPathComponent().path)
    }

    /// Whether `getprop ro.build.characteristics` names a tablet: a comma list such as "tablet,nosdcard"; a phone
    /// says "default" or "nosdcard".
    nonisolated static func isTablet(characteristics: String) -> Bool {
        characteristics.split(separator: ",").contains { $0.trimmingCharacters(in: .whitespacesAndNewlines) == "tablet" }
    }

    /// Whether adb reaches a device over Wi‑Fi, by its serial (the plugin's `isWifiSerial`): an address and port
    /// (`adb connect`), or the mDNS name adb gives a phone paired by Wireless debugging
    /// (`adb-<id>._adb-tls-connect._tcp`, or `._adb._tcp` for one found the older way). Any other serial is a cable's.
    nonisolated static func isWiFiSerial(_ serial: String) -> Bool {
        serial.contains(":") || TextPattern.matches(#"\._adb(-tls-connect)?\._tcp\.?$"#, serial)
    }

    /// `usbKinds`.
    nonisolated static func readUSBKinds(_ ioreg: String) -> Set<PhoneKind> {
        Set(TextPattern.all(#""USB Product Name" = "(iPhone|iPad)""#, in: ioreg).map { $0[1] == "iPad" ? .iPad : .iPhone })
    }

    /// `serverPorts`: node processes only, the first listener per port, sorted by port.
    nonisolated static func readListeners(_ lsof: String) -> [Listener] {
        var found: [Int: Int32] = [:]
        for line in TextPattern.lines(lsof) {
            guard let m = TextPattern.first(#"^node\s+([0-9]+)\s.*TCP \S*:([0-9]+) \(LISTEN\)"#, in: line),
                  let port = m[2].flatMap({ Int($0) }), let pid = m[1].flatMap({ Int32($0) }),
                  serverPortRange.contains(port), found[port] == nil
            else { continue }
            found[port] = pid
        }
        return found.keys.sorted().map { Listener(port: $0, pid: found[$0]!) }
    }

    /// Every port from 8081 to 8099 something listens on, whatever the process: the ports a new server cannot take.
    public nonisolated static func listeningPorts(lsof: String) -> Set<Int> {
        Set(TextPattern.all(#"TCP \S*:([0-9]+) \(LISTEN\)"#, in: lsof).compactMap { $0[1].flatMap { Int($0) } }
            .filter { serverPortRange.contains($0) })
    }

    /// Whether an lsof run read the table: it exits 1, printing nothing, when nothing matches.
    public nonisolated static func lsofAnswered(status: Int32, output: String, timedOut: Bool) -> Bool {
        !timedOut && (status == 0 || (status == 1 && output.isEmpty))
    }

    /// One message of Metro's `/events` → the app bundle just built, or `nil`: its platform ("ios" or "android") and when
    /// it started (`at` of its start's message). The platform is only on the build's start, so `started` keeps build id
    /// → that until its end; a failed build is dropped. Any other message (the app's logs among them) is ignored.
    nonisolated static func builtPlatform(_ message: Data, at: Date = Date(), started: inout [String: HeardBuild]) -> HeardBuild? {
        guard let event = (try? JSONSerialization.jsonObject(with: message)) as? [String: Any],
              let type = event["type"] as? String, let id = event["buildID"] as? String
        else { return nil }
        switch type {
        case "bundle_build_started":
            // A prefetch is Metro warming up, not an app loading.
            guard event["isPrefetch"] as? Bool != true,
                  let details = event["bundleDetails"] as? [String: Any], details["bundleType"] as? String == "bundle",
                  let platform = details["platform"] as? String, ["ios", "android"].contains(platform)
            else { return nil }
            if started.count >= 64 { started.removeAll() }
            started[id] = HeardBuild(platform: platform, startedAt: at, entryFile: details["entryFile"] as? String)
            return nil
        case "bundle_build_done":
            return started.removeValue(forKey: id)
        case "bundle_build_failed":
            started[id] = nil
            return nil
        default:
            return nil
        }
    }

    /// Whether a build from `entryFile` is of an app's main bundle rather than a part of it loaded later (`import()`),
    /// which Metro reports alike: a file at the top of the server's `folder` (an app asks for `index` unless it was
    /// changed), or one in `node_modules` (Expo's entry). One elsewhere in the folder is a part: an app whose main file
    /// is there too isn't live by its builds, only by its other signs. Without the folder, or outside it, it can't be
    /// told: taken as main.
    nonisolated static func isMainEntry(_ entryFile: String, folder: String?) -> Bool {
        if entryFile.hasPrefix("node_modules/") || entryFile.contains("/node_modules/") { return true }
        var path = entryFile
        if path.hasPrefix("/") {
            guard let folder else { return true }
            let root = folder.hasSuffix("/") ? folder : folder + "/"
            guard path.hasPrefix(root) else { return true }
            path.removeFirst(root.count)
        }
        while path.hasPrefix("./") { path.removeFirst(2) }
        return !path.contains("/")
    }

    /// `liveTargets`: one target per name and id, in the order first seen, with all its pages; `[]` for anything but
    /// a JSON array.
    nonisolated static func readTargets(_ json: Data) -> [MetroTarget] {
        guard let list = (try? JSONSerialization.jsonObject(with: json)) as? [Any] else { return [] }
        var found: [MetroTarget] = []
        for case let entry as [String: Any] in list {
            guard let name = entry["deviceName"] as? String else { continue }
            let logical = (entry["reactNative"] as? [String: Any])?["logicalDeviceId"] as? String
            // A page's id is the app's with "-<n>" after it.
            let pageID = entry["id"] as? String
            let page = pageID.map { $0.replacingOccurrences(of: #"-[0-9]+$"#, with: "", options: .regularExpression) }
            let id = logical ?? page ?? name
            if let index = found.firstIndex(where: { $0.name == name && $0.id == id }) {
                if let pageID { found[index].pages.insert(pageID) }
            } else {
                found.append(MetroTarget(name: name, id: id, pages: pageID.map { [$0] } ?? []))
            }
        }
        return found
    }

    /// `androidPackage`: the first package whose letters and digits carry the project's name.
    nonisolated static func readAndroidPackage(_ list: String, projectName: String) -> String? {
        let squashed = TextPattern.squashName(projectName)
        guard !squashed.isEmpty else { return nil }
        for line in TextPattern.lines(list) {
            guard let package = TextPattern.first(#"^package:([A-Za-z0-9_.]+)\s*$"#, in: line)?[1] else { continue }
            if TextPattern.asciiAlphanumerics(package.lowercased()).contains(squashed) { return package }
        }
        return nil
    }

    /// `appBundleId`: the first app whose bundle id or name carries the project's name. Reads the text as the plugin
    /// does (each flat `{…}` with a `bundleIdentifier`), so it does not depend on where devicectl nests the list.
    nonisolated static func readAppleBundleID(_ json: Data, projectName: String) -> String? {
        let squashed = TextPattern.squashName(projectName)
        guard !squashed.isEmpty else { return nil }
        let text = String(decoding: json, as: UTF8.self)
        for app in TextPattern.all(#"\{[^{}]*"bundleIdentifier"\s*:\s*"([^"]+)"[^{}]*\}"#, in: text) {
            let id = app[1] ?? ""
            let name = TextPattern.first(#""name"\s*:\s*"([^"]+)""#, in: app[0] ?? "")?[1] ?? ""
            if TextPattern.asciiAlphanumerics("\(id) \(name)".lowercased()).contains(squashed) { return id }
        }
        return nil
    }

    /// A React Native app's name from its folder's package.json, for finding the app on a phone when no session file
    /// names it: `name`, when `dependencies` has `react-native` and an `ios` or `android` folder is beside the file
    /// (`hasNativeFolder`). `nil` for a library, a web project, or a name with nothing to match an app id by.
    public nonisolated static func appProjectName(packageJSON: Data, hasNativeFolder: Bool) -> String? {
        guard hasNativeFolder,
              let json = (try? JSONSerialization.jsonObject(with: packageJSON)) as? [String: Any],
              let dependencies = json["dependencies"] as? [String: Any], dependencies["react-native"] != nil,
              let name = (json["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              name.count <= 214, !TextPattern.squashName(name).isEmpty
        else { return nil }
        return name
    }

    /// `adb reverse --list` → the Mac's ports an Android device's own ports are forwarded to (the second `tcp:` of
    /// each line, "<device> tcp:8081 tcp:8082"): the app servers it can reach.
    nonisolated static func reversedPorts(adbReverseList list: String) -> Set<Int> {
        Set(TextPattern.all(#"tcp:[0-9]+\s+tcp:([0-9]+)"#, in: list).compactMap { $0[1].flatMap { Int($0) } })
    }

    /// `adb shell pidof <package>…` → whether the app runs: a pid printed is yes; exit status 1 with nothing printed
    /// is no; anything else (a slow device, a phone without pidof, an adb that does not pass the status on) is not
    /// known.
    nonisolated static func isRunning(pidof result: CommandResult) -> Bool? {
        guard !result.timedOut else { return nil }
        let out = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.status == 0, TextPattern.isWhole(#"[0-9]+( [0-9]+)*"#, out) { return true }
        if result.status == 1, out.isEmpty, result.stderr.isEmpty { return false }
        return nil
    }

    /// Of the ports an Android phone is listed on, those adb does not contradict: none while its app is known not to
    /// run, and only those the Mac's side of a reverse reaches when the reverses could be read. A check that could not
    /// be read leaves the list as it is.
    nonisolated static func androidLivePorts(_ ports: [Int], reversed: Set<Int>?, running: Bool?) -> [Int] {
        if running == false { return [] }
        guard let reversed else { return ports }
        return ports.filter(reversed.contains)
    }

    /// `isReleaseCopy`: the first `pkgFlags=[…]` line has no DEBUGGABLE. No such line (not installed) is no release copy.
    nonisolated static func readIsReleaseCopy(_ dumpsys: String) -> Bool {
        for line in TextPattern.lines(dumpsys) {
            guard let flags = TextPattern.first(#"^\s*pkgFlags=\[([^\]]*)\]"#, in: line) else { continue }
            return !TextPattern.matches(#"\bDEBUGGABLE\b"#, flags[1] ?? "")
        }
        return false
    }
}

extension AppServer {
    /// "ios" or "android": the folder of `appAbove`'s it runs in; `nil` when it runs in no such folder.
    var nativeFolder: String? {
        guard appAbove != nil, let folder else { return nil }
        return URL(filePath: folder, directoryHint: .isDirectory).standardized.lastPathComponent
    }

    /// The name of the app's own folder, the one above `nativeFolder`: what to start the server from again, which
    /// the app's package name needn't match (`@acme/harbour` in `mobile`).
    var appFolder: String? {
        guard appAbove != nil, let folder else { return nil }
        return URL(filePath: folder, directoryHint: .isDirectory).standardized.deletingLastPathComponent().lastPathComponent
    }

    /// Started in its app's `ios` or `android` folder: the folder and the app's own folder's name, else `nil`.
    var misplacedIn: (folder: String, app: String)? {
        guard let folder = nativeFolder, let app = appFolder else { return nil }
        return (folder, app)
    }
}
