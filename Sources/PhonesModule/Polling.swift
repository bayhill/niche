import Foundation
import NotchCore
import os

/// What Niche knows of an Android device's shape, by serial: its answer, kept while adb lists the device, or when it
/// last failed to answer, so a device that is slow or busy is asked again only after `shapeRetry`.
enum AndroidShape: Sendable, Equatable {
    case tablet(Bool)
    case unanswered(at: Date)
}

/// A server's folder and that folder's branch, read once per server process (the branch again every slow round).
struct FolderFacts: Sendable, Equatable {
    var folder: String?
    var branch: String?
    /// The React Native app in the folder, from its package.json.
    var project: String?
    /// The app whose `ios` or `android` folder this is, when no app is in the folder itself (`PhonesLogic.appAbove`).
    var appAbove: String?
}

/// What the last round read about live connections, for telling a dead connection from a live one.
struct LinkFacts: Sendable, Equatable {
    /// `lsof -sTCP:ESTABLISHED`, or `nil` when it, or the Mac's addresses, could not be read or were not needed (then
    /// any listed app counts as live).
    var established: String?
    var addresses = MacAddresses()
    /// The Mac's network interfaces to each kind on the cable, apart: an iPad's cable never vouches for an iPhone.
    var cableInterfaces: [PhoneKind: Set<String>] = [:]
    /// The iPhone or iPad behind each cable interface, by `udidKey`, where it could be found.
    var cableOwners: [String: String] = [:]
    var usb: Set<PhoneKind> = []
    /// When `established` was read: a connection in it is first seen then, not when the round began, so one opened
    /// by a build that ended while the round ran isn't taken as older than that build.
    var readAt: Date?
}

/// What one device round learned about a listener on 8081–8099.
struct ServerFacts: Sendable, Equatable {
    var listener: Listener
    var folder: String?
    var branch: String?
    var project: String?
    var appAbove: String?
    /// `pid → parent` for the server and its ancestors.
    var parents: [Int32: Int32]
    /// Metro answered `/json/list` lately: it is an app server, not some other node process.
    var answers: Bool
}

/// A server's last answer to `/json/list`, and how many readings in a row it has missed since.
struct MetroMemory: Sendable, Equatable {
    var pid: Int32
    var targets: [MetroTarget]
    var misses: Int
}

/// An app found on a phone for one project.
struct AppKey: Hashable, Sendable {
    var phoneID: String
    /// `SessionFile.projectName`.
    var project: String
}

/// What the main actor hands a round: what it already knows.
struct RoundInput: Sendable {
    var tools: ToolPaths
    /// The listeners of the last good reading, kept when lsof fails.
    var lastListeners: [Listener]
    var folders: [Int32: FolderFacts]
    var memory: [Int: MetroMemory]
    var lastUSB: Set<PhoneKind>?
    /// devicectl is due by the clock (`slowInterval`).
    var appleDue: Bool
    var apple: [AppleDevice]
    var needsMacName: Bool
    var learned: [String: [String]]
    /// Connects still waiting, whose new app id is learned as their phone's.
    var pending: [ConnectRecord]
    var paths: BuildWatchPaths
    /// A folder's React Native app name.
    var readProject: @Sendable (String) -> String?
    /// When the round runs.
    var at: Date
    /// The clock, for when a reading was taken within the round.
    var clock: @Sendable () -> Date = { Date() }
    /// What the last rounds saw of each phone on each server.
    var presence: [String: [Int: Presence]]
    /// Phone id → when Niche last restarted its app, or a build last installed to it.
    var freshStarts: [String: Date]
    /// Port → the Android packages its project's app may be, for asking a phone whether that app runs.
    var androidPackages: [Int: [String]]
    var androidShapes: [String: AndroidShape]
    /// Port → platform → when its server last finished building an app bundle for it (`PhonesModule.builds`).
    var builds: [Int: [String: Date]] = [:]
    /// Port → platform → when that build started (`PhonesModule.buildStarts`).
    var buildStarts: [Int: [String: Date]] = [:]
    /// Port → the connections to its server no phone held → when each was first seen.
    var foreignSeen: [Int: [String: Date]] = [:]
    /// An iPhone or iPad's `udidKey` → the addresses its local network name last answered with.
    var hostAddresses: [String: Set<String>] = [:]
    /// "name <udidKey>" → when that phone's name was last looked up; "ss <serial>" → when that phone's own table
    /// last went unanswered; "names" → when devicectl's JSON was last asked for.
    var lookupTimes: [String: Date] = [:]
}

/// One round's reading, parsed.
struct RoundResult: Sendable {
    var folders: [Int32: FolderFacts]
    var servers: [ServerFacts]
    /// Each answering server's apps, a server that missed a few answers keeping its last.
    var targetsByPort: [Int: [MetroTarget]]
    var memory: [Int: MetroMemory]
    var usb: Set<PhoneKind>
    /// devicectl and the branches were read this round.
    var wasSlow: Bool
    var apple: [AppleDevice]
    /// Whether devicectl's answer said Xcode is missing; `nil` when it was not asked this round.
    var xcodeMissing: Bool?
    var links: LinkFacts
    var macName: String?
    var learned: [String: [String]]
    var presence: [String: [Int: Presence]]
    /// With `livePort` and `needsReload` set.
    var phones: [Phone]
    /// Only of the Android devices adb lists now.
    var androidShapes: [String: AndroidShape]
    var hostAddresses: [String: Set<String>] = [:]
    var lookupTimes: [String: Date] = [:]
    var foreignSeen: [Int: [String: Date]] = [:]
}

extension PhonesModule {
    /// devicectl takes most of a second: read again only this often, or when the USB set changes.
    nonisolated static let slowInterval: TimeInterval = 10
    nonisolated static let commandTimeout: Duration = .seconds(15)
    /// Asking a device its shape: short, as a device that does not answer at once holds up no round for long.
    nonisolated static let shapeTimeout: Duration = .seconds(2)
    /// How long a device that did not say its shape waits before it is asked again.
    nonisolated static let shapeRetry: TimeInterval = 60
    /// How long a phone's name, or its own table, that went unanswered waits before it is asked again.
    nonisolated static let lookupRetry: TimeInterval = 60
    /// How long before devicectl's JSON is asked again for a device it gave no name.
    nonisolated static let namesRetry: TimeInterval = 600
    /// A server that misses this many answers in a row is gone.
    nonisolated static let missesToDrop = 3
    nonisolated static let listenArguments = ["-nP", "-iTCP:8081-8099", "-sTCP:LISTEN"]
    nonisolated static let establishedArguments = ["-nP", "-iTCP:8081-8099", "-sTCP:ESTABLISHED"]

    // MARK: Devices and servers

    /// One reading of the phones and the app servers. The tools run, and their output is parsed, off the main actor;
    /// this only hands over what it knows and takes the result.
    func refreshDevices() async {
        guard !isRefreshing, !isFixture else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        let tools = await resolvedTools()
        if learned == nil { learned = loadLearned() }
        if !presenceLoaded {
            presenceLoaded = true
            presence = Presence.kept(loadPresence(), now: now())
        }
        let at = now()
        let input = RoundInput(
            tools: tools, lastListeners: serverFacts.map(\.listener), folders: folders, memory: metroMemory, lastUSB: lastUSB,
            appleDue: appleReadAt.map { at.timeIntervalSince($0) >= Self.slowInterval } ?? true, apple: apple,
            needsMacName: snapshot.macName == nil, learned: learned ?? [:], pending: pendingConnects(at: at), paths: paths,
            readProject: readProject, at: at, clock: now, presence: presence, freshStarts: freshStarts(),
            androidPackages: androidPackages(), androidShapes: androidShapes, builds: builds, buildStarts: buildStarts,
            foreignSeen: foreignSeen, hostAddresses: hostAddresses, lookupTimes: lookupTimes
        )
        var round = await Self.readRound(input, runner: runner, metro: metro, processes: processes, rules: rules)
        // A restart that landed while the round ran is newer than what the round read.
        for (phoneID, restarted) in restartedAt where restarted >= at {
            round.presence = PhonesLogic.settled(round.presence, phoneID: phoneID)
            for index in round.phones.indices where round.phones[index].id == phoneID { round.phones[index].settle() }
        }

        folders = round.folders
        serverFacts = round.servers
        hearBuilds()
        targetsByPort = round.targetsByPort
        metroMemory = round.memory
        links = round.links
        apple = round.apple
        hostAddresses = round.hostAddresses
        lookupTimes = round.lookupTimes
        foreignSeen = round.foreignSeen
        presence = round.presence
        androidShapes = round.androidShapes
        if let missing = round.xcodeMissing { xcodeMissing = missing }
        if round.wasSlow {
            lastUSB = round.usb
            appleReadAt = at
        }
        if round.learned != learned {
            learned = round.learned
            saveLearned()
        }
        apply(phones: round.phones, macName: round.macName ?? snapshot.macName)
    }

    /// Port → the Android packages the app its server runs may be: the session's stored one, and any found on an
    /// Android phone for the same project.
    func androidPackages() -> [Int: [String]] {
        let android = Set(snapshot.phones.filter { $0.kind == .android }.map(\.id))
        var found: [Int: [String]] = [:]
        for server in snapshot.servers {
            guard let project = AppProject.of(server, sessions: snapshot.sessions) else { continue }
            var names = [project.apps.android].compactMap(\.self)
            if let name = project.name {
                names += appIDs.filter { $0.key.project == name && android.contains($0.key.phoneID) }.map(\.value)
            }
            let valid = Set(names.filter(PhonesLogic.isAndroidPackage)).sorted()
            if !valid.isEmpty { found[server.port] = valid }
        }
        return found
    }

    /// Phone id → the last time its app started afresh by Niche's doing: a Connect or Restart App, or a build that
    /// installed to it.
    func freshStarts() -> [String: Date] {
        var starts = restartedAt
        for session in snapshot.sessions where session.isAppFolder {
            for build in session.allBuilds where build.status == .done {
                guard let ended = build.endedDate, let phone = rules.phone(for: build, in: snapshot.phones) else { continue }
                starts[phone.id] = max(starts[phone.id] ?? ended, ended)
            }
        }
        return starts
    }

    /// The Connects whose new app id may be learned: still launching, or within their wait.
    func pendingConnects(at date: Date) -> [ConnectRecord] {
        connects.values.filter { $0.status == .connecting && ($0.isLaunching || date.timeIntervalSince($0.at) < PhonesTimers.connect) }
    }

    /// Runs the tools and parses what they print: lsof, libproc, Metro, ioreg, adb, devicectl now and then, and the
    /// connection tables only while a phone and a server are both there to match.
    @concurrent nonisolated static func readRound(
        _ input: RoundInput, runner: any CommandRunning, metro: any MetroReading, processes: any ProcessTableReading,
        rules: PhonesRules
    ) async -> RoundResult {
        let timeout = commandTimeout
        let lsof = await runner.run(ToolPaths.lsof, arguments: listenArguments, timeout: timeout)
        let listenRead = PhonesLogic.lsofAnswered(status: lsof.status, output: lsof.text, timedOut: lsof.timedOut)
        let listeners = listenRead ? rules.listeners(lsof.text) : input.lastListeners

        async let lists = readTargets(ports: listeners.map(\.port), metro: metro, rules: rules)
        async let ioreg = runner.run(ToolPaths.ioreg, arguments: ["-p", "IOUSB", "-l", "-w0"], timeout: timeout)
        async let adb = adbList(input.tools.adb, runner: runner)
        let (answered, usbText, adbText) = await (lists, ioreg, adb)
        let usb = rules.usbKinds(usbText.text)

        // A server keeps its last answer through a couple of missed ones; a new process on the port starts afresh.
        var memory: [Int: MetroMemory] = [:]
        var targetsByPort: [Int: [MetroTarget]] = [:]
        for listener in listeners {
            if let targets = answered[listener.port] {
                memory[listener.port] = MetroMemory(pid: listener.pid, targets: targets, misses: 0)
                targetsByPort[listener.port] = targets
            } else if var last = input.memory[listener.port], last.pid == listener.pid, last.misses + 1 < missesToDrop {
                last.misses += 1
                memory[listener.port] = last
                targetsByPort[listener.port] = last.targets
            }
        }

        // devicectl and the branches: when the USB set changes, and every `slowInterval`.
        var folders = input.folders.filter { pid, _ in listeners.contains { $0.pid == pid } }
        let wasSlow = usb != input.lastUSB || input.appleDue
        var apple = input.apple
        var xcodeMissing: Bool?
        var namesAskedAt: Date?
        if wasSlow {
            let list = await runner.run(ToolPaths.xcrun, arguments: ["devicectl", "list", "devices"], timeout: timeout)
            if list.succeeded {
                apple = rules.appleDevices(list.text).map { device in
                    var device = device
                    device.hostname = input.apple.first { PhonesLogic.udidKey($0.udid) == PhonesLogic.udidKey(device.udid) }?.hostname
                    return device
                }
                // Each device's name on the local network, for telling its connections from another's: asked only with
                // two phones in reach or another app on a server (a Simulator, a device not paired), once, and for a
                // device it gave none, again after `namesRetry`.
                let inReach = apple.count + (adbText.map(PhonesLogic.adbDeviceCount) ?? 0)
                let crowded = targetsByPort.values.contains { $0.count > 1 }
                let retry = input.lookupTimes["names"].map { input.at.timeIntervalSince($0) >= Self.namesRetry } ?? true
                if inReach > 1 || crowded, apple.contains(where: { $0.hostname == nil || ($0.hostname == "" && retry) }) {
                    namesAskedAt = input.at
                    let json = await runner.run(
                        ToolPaths.xcrun, arguments: ["devicectl", "list", "devices", "-q", "--json-output", "/dev/stdout"],
                        timeout: timeout
                    )
                    let names = json.succeeded ? PhonesLogic.appleHostnames(devicectlJSON: json.stdout) : [:]
                    for index in apple.indices where apple[index].hostname?.isEmpty != false {
                        // "" for asked, with no name given: asked again only after `namesRetry`.
                        apple[index].hostname = names[PhonesLogic.udidKey(apple[index].udid)] ?? ""
                    }
                }
            }
            xcodeMissing = PhonesLogic.xcodeIsMissing(
                status: list.status, stderr: String(decoding: list.stderr, as: UTF8.self), timedOut: list.timedOut
            )
            for (pid, facts) in folders {
                folders[pid]?.branch = await branch(of: facts.folder, git: input.tools.git, runner: runner)
            }
        }
        for listener in listeners where folders[listener.pid] == nil {
            let folder = processes.workingDirectory(of: listener.pid)
            let project = folder.flatMap(input.readProject)
            folders[listener.pid] = FolderFacts(
                folder: folder, branch: await branch(of: folder, git: input.tools.git, runner: runner),
                project: project,
                appAbove: project == nil ? folder.flatMap { PhonesLogic.appAbove($0, readProject: input.readProject) } : nil
            )
        }
        var macName: String?
        if input.needsMacName {
            let local = await runner.run(ToolPaths.scutil, arguments: ["--get", "LocalHostName"], timeout: timeout)
            let name = local.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if local.succeeded, !name.isEmpty { macName = "\(name.lowercased()).local" }
        }

        var phones = rules.phones(apple, adbText.map { rules.androidDevices($0) } ?? [], usb)
        let androidShapes = await androidShapes(of: phones, known: input.androidShapes, adb: input.tools.adb, at: input.at, runner: runner)
        for index in phones.indices where phones[index].kind == .android {
            if case .tablet(let isTablet) = androidShapes[phones[index].id] { phones[index].isAndroidTablet = isTablet }
        }
        // Whether a connection is still alive matters only with a phone to match and a server to match it on.
        var links = LinkFacts(usb: usb)
        if phones.contains(where: { $0.link != .off }), !targetsByPort.isEmpty {
            async let ifconfig = runner.run(ToolPaths.ifconfig, arguments: [], timeout: timeout)
            async let established = runner.run(ToolPaths.lsof, arguments: establishedArguments, timeout: timeout)
            async let tree = runner.run(ToolPaths.ioreg, arguments: ["-w0", "-t", "-r", "-c", "IONetworkInterface"], timeout: timeout)
            let (ifconfigText, establishedText, treeText) = await (ifconfig, established, tree)
            links = linkFacts(
                established: establishedText, ifconfig: ifconfigText, tree: treeText, usb: usb, usbText: usbText.text, rules: rules
            )
            links.readAt = input.clock()
        }

        // Who is live where: a Connect's new app id on its port is that phone's.
        let learned = rules.learnIDs(input.learned, input.pending, targetsByPort, phones)
        let known = rules.targetOwners(learned)
        // The connections each app holds to its server, where they can be read: Fast Refresh's is the one that
        // never comes back.
        // Every device adb has, emulators included: their adb connections can't be told from a phone's.
        let adbDevices = adbText.map(PhonesLogic.adbDeviceCount) ?? 0
        // Each app's connections, first by what is known without asking (the cables, the devices' last answers to
        // their names). Where that leaves one unknown, the phones are asked: each iPhone and iPad's name on the local
        // network, each Android phone's own table. One that doesn't answer isn't asked again for `lookupRetry`.
        func count(wifiOwners: [String: String], androidTables: [String: String])
            -> (found: [String: [Int: Set<String>]], unknown: Bool, unknownIDs: Set<String>) {
            var found: [String: [Int: Set<String>]] = [:]
            var unknown = false
            var unknownIDs: Set<String> = []
            for phone in phones {
                for port in targetsByPort.keys {
                    // Where it is listed, where it held connections while live (those may outlast its listing), and for
                    // an Android phone anywhere: adb's connections are its own, listed or not.
                    let listed = PhonesLogic.isLive(phone, targets: targetsByPort[port] ?? [], known: known)
                    let held = input.presence[phone.id]?[port]?.held != nil
                    guard listed || held || phone.kind == .android else { continue }
                    // Held there while it was last seen, and not gone since: a phone whose app has left is not asked.
                    let holding = held && input.presence[phone.id]?[port]?.isAway != true
                    if let mine = PhonesLogic.appConnections(
                        of: phone, port: port, phones: phones, targetsByPort: targetsByPort, known: known,
                        established: links.established, addresses: links.addresses, cableInterfaces: links.cableInterfaces,
                        adbDevices: adbDevices, cableOwners: links.cableOwners, wifiOwners: wifiOwners,
                        androidTable: androidTables[phone.id]
                    ) {
                        found[phone.id, default: [:]][port] = mine
                    } else if links.established != nil, phone.link != .off, listed || holding {
                        unknown = true
                        unknownIDs.insert(phone.id)
                    }
                }
            }
            return (found, unknown, unknownIDs)
        }
        let appleIDs = Set(phones.filter { $0.kind != .android }.map { PhonesLogic.udidKey($0.id) })
        var hostAddresses = input.hostAddresses.filter { appleIDs.contains($0.key) }
        var lookupTimes = input.lookupTimes.filter { key, at in
            input.at.timeIntervalSince(at) < (key == "names" || key.hasPrefix("again ") ? Self.namesRetry : Self.lookupRetry)
        }
        if let namesAskedAt { lookupTimes["names"] = namesAskedAt }
        var counted = count(wifiOwners: PhonesLogic.wifiOwners(hostAddresses), androidTables: [:])
        // The connections to the servers that no phone holds and Niche didn't open (`PhonesLogic.foreign`), with adb's
        // while adb has a device that is no phone in reach (an emulator).
        let serverPorts = Set(listeners.map(\.port))
        let androidInReach = phones.filter { $0.kind == .android && $0.link != .off }.count
        func foreign(_ found: [String: [Int: Set<String>]]) -> [Int: Set<String>]? {
            links.established.map { established in
                var owned: [Int: Set<String>] = [:]
                for byPort in found.values { for (port, names) in byPort { owned[port, default: []].formUnion(names) } }
                return PhonesLogic.foreign(
                    established: established, ports: serverPorts, addresses: links.addresses, owned: owned,
                    ownPid: ProcessInfo.processInfo.processIdentifier, countAdb: adbDevices > androidInReach
                )
            }
        }
        // The names are looked up again now and then while a connection from the network is no phone's (another
        // device's, or a phone's whose name answered with only some of its addresses): at most once a `lookupRetry`,
        // answered or not, and a name already answered only once a `namesRetry`, so a device that never answers to
        // a phone's name (an Android phone on Wi-Fi, another computer) doesn't keep them asked. A Simulator, on the
        // Mac itself, needs none.
        let unowned = foreign(counted.found)?.values.contains { $0.contains { !$0.hasPrefix("local ") } } ?? false
        if counted.unknown || unowned {
            let names: [(String, String)] = phones.filter { $0.kind != .android && $0.link != .off }.compactMap { phone in
                let key = PhonesLogic.udidKey(phone.id)
                guard lookupTimes["name \(key)"] == nil else { return nil }
                if !counted.unknown, hostAddresses[key] != nil, lookupTimes["again \(key)"] != nil { return nil }
                return apple.first { PhonesLogic.udidKey($0.udid) == key }?.hostname.flatMap { $0.isEmpty ? nil : (key, $0) }
            }
            // A phone's own table is what counts its connections, so it is read every round it is needed: only for a
            // phone whose own count is unknown.
            let androids = phones.filter {
                $0.kind == .android && counted.unknownIDs.contains($0.id) && $0.link != .off && !$0.needsApproval
                    && lookupTimes["ss \($0.id)"] == nil
            }
            async let looked = lookUp(names, runner: runner)
            async let asked = androidTables(of: androids, adb: input.tools.adb, runner: runner)
            let (answers, tables) = await (looked, asked)
            for (key, _) in names {
                if let found = answers[key] { hostAddresses[key] = found }
                lookupTimes["name \(key)"] = input.at
                lookupTimes["again \(key)"] = input.at
            }
            for phone in androids where tables[phone.id] == nil { lookupTimes["ss \(phone.id)"] = input.at }
            var owned = hostAddresses
            for (id, table) in tables {
                owned[PhonesLogic.udidKey(id)] = PhonesLogic.androidConnections(ss: table, port: 0, addresses: links.addresses).own
            }
            counted = count(wifiOwners: PhonesLogic.wifiOwners(owned), androidTables: tables)
        }
        let connections = counted.found
        let foundForeign = foreign(connections)
        let foreignSeen = foundForeign.map { PhonesLogic.foreignSeen(input.foreignSeen, found: $0, at: links.readAt ?? input.at) } ?? input.foreignSeen
        // What each server sent over adb's connections, where an Android phone's are adb's: a load's download is how
        // its load shows (`PhonesLogic.downloads`). About 10 ms a server.
        let byPid = Dictionary(listeners.map { ($0.port, $0.pid) }, uniquingKeysWith: { first, _ in first })
        let bytePorts = Set(phones.filter { $0.kind == .android && $0.link != .off }.flatMap { phone in
            (connections[phone.id] ?? [:]).filter { _, held in held.allSatisfy { $0.hasPrefix("adb ") } }.keys
        }).filter { byPid[$0] != nil && lookupTimes["nettop \($0)"] == nil }
        var downloads: [Int: Set<String>] = [:]
        await withTaskGroup(of: (Int, Set<String>?).self) { group in
            for port in bytePorts {
                let pid = byPid[port] ?? 0
                group.addTask {
                    let text = await runner.run(
                        ToolPaths.nettop, arguments: ["-p", "\(pid)", "-L", "1", "-m", "tcp", "-J", "bytes_in,bytes_out", "-n", "-x"],
                        timeout: shapeTimeout
                    )
                    return (port, text.succeeded ? PhonesLogic.downloads(nettop: text.text, port: port) : nil)
                }
            }
            // One that fails waits `lookupRetry`, so a hung nettop holds up no round for long, nor every round.
            for await (port, found) in group {
                if let found { downloads[port] = found } else { lookupTimes["nettop \(port)"] = input.at }
            }
        }
        // Only this round's answers are sightings; a server that missed one keeps what it said for the card alone.
        let presence = PhonesLogic.presence(
            input.presence, phones: phones, answered: answered,
            listeners: Dictionary(listeners.map { ($0.port, $0.pid) }, uniquingKeysWith: { first, _ in first }),
            known: known, freshStarts: input.freshStarts, now: input.at,
            branches: Dictionary(
                listeners.compactMap { l in folders[l.pid]?.branch.map { (l.port, $0) } }, uniquingKeysWith: { first, _ in first }
            ),
            connections: connections, connectionsRead: links.established != nil, builds: input.builds,
            downloads: downloads, buildStarts: input.buildStarts, foreignSeen: foundForeign == nil ? nil : foreignSeen,
            readAt: links.readAt
        )
        for index in phones.indices {
            var ports = rules.livePorts(
                phones[index], targetsByPort, known, links.established, links.addresses, links.cableInterfaces, links.usb
            )
            // Kept on a server that no longer lists it, by a connection it still holds there.
            let kept = (presence[phones[index].id] ?? [:]).filter { port, seen in
                // Only by a server that answered this round: one that missed it says nothing, and is dropped after three.
                answered[port] != nil && seen.seen == input.at && !seen.isAway
                    && !PhonesLogic.isLive(phones[index], targets: targetsByPort[port] ?? [], known: known)
            }.keys
            ports += kept.filter { !ports.contains($0) }.sorted()
            // Kept or listed, the same checks: two of a kind can't be told apart, and an Android app must be running
            // with adb's reverse in place.
            ports = PhonesLogic.onlyTellable(ports, phone: phones[index], phones: phones, targetsByPort: targetsByPort, known: known)
            if phones[index].kind == .android, !phones[index].needsApproval, !ports.isEmpty, let adb = input.tools.adb {
                ports = await androidLivePorts(ports, phone: phones[index], adb: adb, packages: input.androidPackages, runner: runner)
            }
            let live = PhonesLogic.freshestPort(ports, presence: presence[phones[index].id] ?? [:])
            phones[index].livePort = live
            let seen = live.flatMap { presence[phones[index].id]?[$0] }
            phones[index].needsReload = seen?.needsReload ?? false
            phones[index].loadedBranch = seen?.needsReload == true ? seen?.branch : nil
            phones[index].liveSince = seen?.since
        }

        let servers = listeners.map { listener in
            let facts = folders[listener.pid]
            return ServerFacts(
                listener: listener, folder: facts?.folder, branch: facts?.branch, project: facts?.project, appAbove: facts?.appAbove,
                parents: processes.ancestry(of: listener.pid), answers: targetsByPort[listener.port] != nil
            )
        }
        return RoundResult(
            folders: folders, servers: servers, targetsByPort: targetsByPort, memory: memory,
            usb: usb, wasSlow: wasSlow, apple: apple, xcodeMissing: xcodeMissing, links: links, macName: macName, learned: learned,
            presence: presence, phones: phones, androidShapes: androidShapes, hostAddresses: hostAddresses,
            lookupTimes: lookupTimes, foreignSeen: foreignSeen
        )
    }

    /// Each Android phone's `ss -tnH state established`, by its serial, all at once and briefly; one that does not
    /// answer is left out.
    nonisolated static func androidTables(of phones: [Phone], adb: URL?, runner: any CommandRunning) async -> [String: String] {
        guard let adb, !phones.isEmpty else { return [:] }
        return await withTaskGroup(of: (String, String?).self) { group in
            for phone in phones {
                group.addTask {
                    let answer = await runner.run(
                        adb, arguments: ["-s", phone.id, "shell", "ss", "-tnH", "state", "established"], timeout: shapeTimeout
                    )
                    return (phone.id, answer.succeeded ? answer.text : nil)
                }
            }
            var tables: [String: String] = [:]
            for await (id, table) in group { if let table { tables[id] = table } }
            return tables
        }
    }

    /// Each name's addresses on the local network (`dscacheutil`), by the key given with it, all at once and
    /// briefly; a name that gives none is left out.
    nonisolated static func lookUp(_ names: [(key: String, name: String)], runner: any CommandRunning) async -> [String: Set<String>] {
        await withTaskGroup(of: (String, Set<String>).self) { group in
            for (key, name) in names {
                group.addTask {
                    let answer = await runner.run(
                        ToolPaths.dscacheutil, arguments: ["-q", "host", "-a", "name", name], timeout: shapeTimeout
                    )
                    return (key, answer.succeeded ? PhonesLogic.hostAddresses(dscacheutil: answer.text) : [])
                }
            }
            var found: [String: Set<String>] = [:]
            for await (key, addresses) in group where !addresses.isEmpty { found[key] = addresses }
            return found
        }
    }

    /// Each listed Android device's shape, by its `ro.build.characteristics`. A device's answer never changes, so it is
    /// kept for as long as adb lists the device, offline or not; dropped when it leaves the list, as a serial such as
    /// an IP address may come back as another device. Only a device adb can talk to is asked, all of them at once and
    /// briefly; one that does not answer is asked again after `shapeRetry`.
    nonisolated static func androidShapes(
        of phones: [Phone], known: [String: AndroidShape], adb: URL?, at: Date, runner: any CommandRunning
    ) async -> [String: AndroidShape] {
        let android = phones.filter { $0.kind == .android }
        let listed = Set(android.map(\.id))
        var shapes = known.filter { listed.contains($0.key) }
        guard let adb else { return shapes }
        let due = android.filter { phone in
            guard phone.link != .off, !phone.needsApproval else { return false }
            switch shapes[phone.id] {
            case nil: return true
            case .tablet: return false
            case .unanswered(let since): return at.timeIntervalSince(since) >= shapeRetry
            }
        }
        await withTaskGroup(of: (String, Bool?).self) { group in
            for phone in due {
                group.addTask {
                    let answer = await runner.run(
                        adb, arguments: ["-s", phone.id, "shell", "getprop", "ro.build.characteristics"], timeout: shapeTimeout
                    )
                    return (phone.id, answer.succeeded ? PhonesLogic.isTablet(characteristics: answer.text) : nil)
                }
            }
            for await (serial, isTablet) in group {
                shapes[serial] = isTablet.map(AndroidShape.tablet) ?? .unanswered(at: at)
            }
        }
        return shapes
    }

    /// An Android phone's listed ports, less those adb contradicts: the app known not to run (`pidof`, when its
    /// package is known), or no reverse from the phone to the port's server. Comes in on loopback through adb, so the
    /// connection table cannot tell.
    nonisolated static func androidLivePorts(
        _ ports: [Int], phone: Phone, adb: URL, packages: [Int: [String]], runner: any CommandRunning
    ) async -> [Int] {
        let reverse = await runner.run(adb, arguments: ["-s", phone.id, "reverse", "--list"], timeout: commandTimeout)
        let reversed = reverse.succeeded ? PhonesLogic.reversedPorts(adbReverseList: reverse.text) : nil
        let names = Set(ports.flatMap { packages[$0] ?? [] }).sorted()
        var running: Bool?
        if !names.isEmpty {
            let pidof = await runner.run(adb, arguments: ["-s", phone.id, "shell", "pidof"] + names, timeout: commandTimeout)
            running = PhonesLogic.isRunning(pidof: pidof)
        }
        return PhonesLogic.androidLivePorts(ports, reversed: reversed, running: running)
    }

    /// The connection facts from their three readings. A connection counts only by the Mac address it came in on, so
    /// the table says nothing without the addresses: when lsof or ifconfig could not be read, `established` is `nil`
    /// and the servers' lists decide, as they do with no table at all.
    nonisolated static func linkFacts(
        established: CommandResult, ifconfig: CommandResult, tree: CommandResult, usb: Set<PhoneKind>, usbText: String,
        rules: PhonesRules
    ) -> LinkFacts {
        let tableRead = PhonesLogic.lsofAnswered(status: established.status, output: established.text, timedOut: established.timedOut)
        let addressesRead = ifconfig.succeeded && !ifconfig.text.isEmpty
        return LinkFacts(
            established: tableRead && addressesRead ? established.text : nil,
            addresses: addressesRead ? rules.macAddresses(ifconfig.text) : MacAddresses(),
            cableInterfaces: rules.cableInterfaces(tree.text).mapValues { Set($0) },
            cableOwners: PhonesLogic.cableOwners(ioregTree: tree.text, usb: usbText),
            usb: usb
        )
    }

    /// The tools the last readings found this Mac without.
    var missingTools: Set<PhoneTool> {
        var missing: Set<PhoneTool> = []
        if xcodeMissing { missing.insert(.xcode) }
        if let tools, tools.adb == nil, !tools.shellTimedOut { missing.insert(.adb) }
        return missing
    }

    /// Settles the Connects against where the phones are live, and publishes the snapshot.
    func apply(phones: [Phone], macName: String?) {
        let at = now()
        for phone in phones {
            guard let record = connects[phone.id], let live = phone.livePort else { continue }
            // Reached its server; or live elsewhere and no longer waiting (an app still on its old server while its
            // restart is under way is not an answer).
            let waiting = record.status == .connecting && (record.isLaunching || at.timeIntervalSince(record.at) < PhonesTimers.connect)
            if live == record.port || !waiting { connects[phone.id] = nil }
        }
        let next = Snapshot(
            phones: phones, servers: servers(sessions: snapshot.sessions), sessions: snapshot.sessions,
            macName: macName, missingTools: missingTools, checkedAt: at, otherPluginVersions: snapshot.otherPluginVersions
        )
        connects = PhonesLogic.settledConnects(connects, servedPorts: Set(next.servers.map(\.port)), at: at)
        unhideReturning(phones)
        publish(next)
    }

    /// The app servers, each with its owner among the app-folder `sessions`.
    func servers(sessions: [SessionFile]) -> [AppServer] {
        let sessions = sessions.filter(\.isAppFolder)
        return serverFacts.filter(\.answers).map { facts in
            AppServer(
                port: facts.listener.port, pid: facts.listener.pid, folder: facts.folder, branch: facts.branch,
                ownerSessionID: rules.owner(facts.listener, facts.folder, facts.parents, sessions),
                projectName: facts.project, appAbove: facts.appAbove
            )
        }
    }

    private func publish(_ next: Snapshot) {
        // `checkedAt` alone changing is no reason to redraw.
        var same = next
        same.checkedAt = snapshot.checkedAt
        if same == snapshot { snapshot.checkedAt = next.checkedAt; return }
        Motion.animate(Motion.morph) { snapshot = next }
    }

    /// The folder's branch, or `nil` (detached, not a repository, no folder).
    nonisolated static func branch(of folder: String?, git: URL, runner: any CommandRunning) async -> String? {
        guard let folder else { return nil }
        let result = await runner.run(git, arguments: ["-C", folder, "branch", "--show-current"], timeout: commandTimeout)
        let branch = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.succeeded && !branch.isEmpty ? branch : nil
    }

    /// The login shell's PATH and the tools on it, read once; asked once more when the shell did not answer in time.
    func resolvedTools() async -> ToolPaths {
        if let tools {
            guard tools.shellTimedOut, !toolsRetried else { return tools }
            toolsRetried = true
        }
        let found = await ToolPaths.resolve(runner: runner, home: home, appEnvironment: appEnvironment, isExecutable: isExecutable)
        tools = found
        let shell = found.shellTimedOut ? ", the login shell timed out" : ""
        log?.info("adb \(found.adb == nil ? "not found" : "found", privacy: .public)\(shell, privacy: .public)")
        return found
    }

    /// Each port's apps, for the ports whose server answered.
    nonisolated static func readTargets(ports: [Int], metro: any MetroReading, rules: PhonesRules) async -> [Int: [MetroTarget]] {
        await withTaskGroup(of: (Int, Data?).self) { group in
            for port in ports { group.addTask { (port, await metro.list(port: port)) } }
            var found: [Int: [MetroTarget]] = [:]
            for await (port, data) in group {
                if let data { found[port] = rules.targets(data) }
            }
            return found
        }
    }

    nonisolated static func adbList(_ adb: URL?, runner: any CommandRunning) async -> String? {
        guard let adb else { return nil }
        let result = await runner.run(adb, arguments: ["devices", "-l"], timeout: commandTimeout)
        return result.succeeded ? result.text : nil
    }

    // MARK: Presence

    func loadPresence() -> [String: [Int: Presence]] {
        guard let data = try? Data(contentsOf: paths.presence),
              let map = try? JSONDecoder().decode([String: [Int: Presence]].self, from: data) else { return [:] }
        return map
    }

    func savePresence(changedMoreThanSightings: Bool) {
        guard presenceLoaded, !isFixture else { return }
        let at = now()
        if !changedMoreThanSightings, let saved = presenceSavedAt, at.timeIntervalSince(saved) < 60 { return }
        presenceSavedAt = at
        presenceSaved = presence
        guard let data = try? BuildWatchJSON.encode(presence) else { return }
        do { try PrivateFiles.write(data, to: paths.presence) } catch {
            log?.error("could not keep what was seen of the phones: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Learned app ids

    func loadLearned() -> [String: [String]] {
        guard let data = try? Data(contentsOf: paths.learnedDeviceIDs),
              let map = try? JSONDecoder().decode([String: [String]].self, from: data) else { return [:] }
        return map
    }

    func saveLearned() {
        guard let learned, let data = try? BuildWatchJSON.encode(learned) else { return }
        do { try PrivateFiles.write(data, to: paths.learnedDeviceIDs) } catch {
            log?.error("could not keep the learned device ids: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Session files

    /// Reads the session files (fresh ones only), deletes those over a day old and the requests of sessions whose
    /// file is gone, then updates the servers' owners, the wing and the auto-connect.
    func readSessions() async {
        guard !isFixture else { return }
        let (sessions, otherVersions, liveOthers) = await Self.loadSessions(folder: paths.sessions, now: now(), processes: processes)
        if liveOthers != snapshot.otherPluginVersions { snapshot.otherPluginVersions = liveOthers }
        for version in otherVersions.subtracting(loggedVersions).sorted() {
            loggedVersions.insert(version)
            log?.notice("skipping session files of build-watch contract version \(version, privacy: .public): this Niche reads version \(SessionFile.currentVersion, privacy: .public); update Niche or the plugin so they match")
        }
        await Self.pruneRequests(paths: paths, now: now())
        if !sessionsSeeded {
            // Builds that finished before this start were connected then, or are left to the person.
            sessionsSeeded = true
            for session in sessions {
                for build in session.allBuilds where build.status == .done { autoConnected.insert(session.buildKey(build)) }
            }
        }
        if sessions != snapshot.sessions {
            if !isFixture, PhonesLogic.aBuildFinished(from: snapshot.sessions, to: sessions) { Haptics.success() }
            var next = snapshot
            next.sessions = sessions
            next.servers = servers(sessions: sessions)
            Motion.animate(Motion.morph) { snapshot = next }
            readSoonerIfDue()
        }
        updateActivity()
        autoConnectAfterInstall()
    }

    /// The fresh session files in `folder`: `updatedAt` under 60 s old, the session's process alive (or not named),
    /// and `sessionId` the file's own name. Files over a day old are deleted, and so are temporary files (`*.tmp`) a
    /// write left behind; anything unreadable is skipped, and so is a file of another contract version, whose version
    /// is returned in `otherVersions`, and once more in `liveOthers` for each such session that is live by the same
    /// rule (fresh, its process alive).
    @concurrent nonisolated static func loadSessions(
        folder: URL, now: Date, processes: any ProcessTableReading
    ) async -> (sessions: [SessionFile], otherVersions: Set<Int>, liveOthers: [Int]) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return ([], [], []) }
        var sessions: [SessionFile] = []
        var otherVersions: Set<Int> = []
        var liveOthers: [Int] = []
        func removeIfOld(_ url: URL) {
            let modified = (try? fm.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
            if let modified, now.timeIntervalSince(modified) > PhonesTimers.sessionKeep { try? fm.removeItem(at: url) }
        }
        for name in names.sorted() where name.hasSuffix(".tmp") {
            removeIfOld(folder.appending(path: name, directoryHint: .notDirectory))
        }
        for name in names.sorted() where name.hasSuffix(".json") {
            let url = folder.appending(path: name, directoryHint: .notDirectory)
            guard let data = try? Data(contentsOf: url) else {
                removeIfOld(url)
                continue
            }
            if let version = BuildWatchJSON.version(of: data), version != SessionFile.currentVersion {
                otherVersions.insert(version)
                if let live = BuildWatchJSON.liveness(of: data), now.timeIntervalSince(live.updatedAt) < PhonesTimers.sessionFresh,
                   live.pid.map(processes.isAlive) ?? true {
                    liveOthers.append(version)
                }
                removeIfOld(url)
                continue
            }
            guard let file = try? BuildWatchJSON.decodeSession(data) else {
                removeIfOld(url)
                continue
            }
            let age = now.timeIntervalSince(file.updatedDate)
            if age > PhonesTimers.sessionKeep {
                try? fm.removeItem(at: url)
                continue
            }
            // Requests go to the folder `sessionId` names: a file speaks only for the session it is named after.
            guard "\(file.sessionID).json" == name, age < PhonesTimers.sessionFresh else { continue }
            if let pid = file.pid, !processes.isAlive(pid) { continue }
            sessions.append(file)
        }
        return (sessions, otherVersions, liveOthers)
    }

    /// Removes `requests/<id>/` for each session whose file is gone (a stale file keeps its folder: the session may
    /// come back), and in the others, temporary files (`*.tmp`) over a day old that a write left behind.
    @concurrent nonisolated static func pruneRequests(paths: BuildWatchPaths, now: Date) async {
        let fm = FileManager.default
        let root = paths.root.appending(path: "requests", directoryHint: .isDirectory)
        guard let names = try? fm.contentsOfDirectory(atPath: root.path) else { return }
        for name in names {
            var isFolder: ObjCBool = false
            let folder = root.appending(path: name, directoryHint: .isDirectory)
            guard fm.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else { continue }
            guard fm.fileExists(atPath: paths.session(name).path) else {
                try? fm.removeItem(at: folder)
                continue
            }
            for file in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where file.hasSuffix(".tmp") {
                let url = folder.appending(path: file, directoryHint: .notDirectory)
                let modified = (try? fm.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
                if let modified, now.timeIntervalSince(modified) > PhonesTimers.sessionKeep { try? fm.removeItem(at: url) }
            }
        }
    }

    /// The wing: assigned only when it changes. While it changes with time (a running build's clock, failed builds
    /// taking turns), ticks each time it does.
    func updateActivity() {
        let at = now()
        let snapshot = snapshot, rules = rules
        let activity = PhonesActivity.make(sessions: snapshot.sessions, dismissed: dismissed, now: at) { session, build in
            guard let phone = rules.phone(for: build, in: snapshot.phones),
                  let port = PhonesLogic.servingPort(for: session, servers: snapshot.servers) ?? build.port,
                  phone.isLive(on: port, since: build.startedDate) else { return nil }
            return phone.name
        }
        if activity != liveActivity { liveActivity = activity }
        let wait = PhonesActivity.untilNextChange(sessions: snapshot.sessions, dismissed: dismissed, now: at)
        if wait == nil {
            turnTask?.cancel(); turnTask = nil
        } else if turnTask == nil, !isFixture {
            startTicking()
        }
    }

    /// Wakes when the wing next changes (`PhonesActivity.untilNextChange`) and updates it, until nothing in it moves
    /// with time. Only one runs. The session reads alone come every few seconds, so a build's clock skipped seconds.
    private func startTicking() {
        let sleep = sleep, now = now, sessions = snapshot.sessions, dismissed = dismissed
        turnTask = Task { [weak self] in
            // A little past the boundary, so an early wake never lands on the second or turn before.
            guard let next = PhonesActivity.untilNextChange(sessions: sessions, dismissed: dismissed, now: now()) else { return }
            let wait = next + 0.02
            do { try await RealClock.sleep(.milliseconds(Int(wait * 1000)), using: sleep) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.turnTask = nil
            self.updateActivity()  // Waits for the next change while the wing still moves with time.
        }
    }

    // MARK: Builds

    /// Listens to each app server's builds (Metro's `/events`), one listener per server process: a new process on a
    /// port gets a new one at once, a gone one's ends. One whose stream ended (the Mac slept, the server dropped it,
    /// or it has no `/events`) is opened again after `buildsRetry`, or `buildsRetrySoon` while the server is new (it
    /// may not have been ready). A stream that ran a while and ended sets off rounds soon, so a server restarted is
    /// found, and listened to, within seconds: the builds right after a restart tell a stale app from a loaded one.
    /// A server process whose stream failed at once, with nothing heard, `buildsRefusedLimit` times in a row has no
    /// `/events` (another dev server): it isn't asked again, and its failures set off no rounds.
    func hearBuilds() {
        guard !isFixture, running else { return }
        let servers = Dictionary(serverFacts.map { ($0.listener.port, $0.listener.pid) }, uniquingKeysWith: { first, _ in first })
        for (port, hearing) in buildListeners where servers[port] != hearing.pid {
            hearing.task.cancel()
            buildListeners[port] = nil
            builds[port] = nil
            buildStarts[port] = nil
        }
        let at = now()
        for (port, pid) in servers where buildListeners[port] == nil {
            if buildsFirstAsked[port]?.pid != pid { buildsFirstAsked[port] = (pid, at) }
            let isNew = buildsFirstAsked[port].map { at.timeIntervalSince($0.at) < Self.newServer } ?? true
            let retry = isNew ? Self.buildsRetrySoon : Self.buildsRetry
            guard buildsEndedPid[port] != pid || (buildsEnded[port].map { at.timeIntervalSince($0) >= retry } ?? true) else { continue }
            if let refused = buildsRefused[port], refused.pid == pid, refused.count >= Self.buildsRefusedLimit { continue }
            let heard = metro.builds(port: port)
            let opened = at
            let task = Task { [weak self] in
                var heardAny = false
                for await built in heard {
                    guard let self, !Task.isCancelled else { return }
                    heardAny = true
                    self.heardBuild(built, port: port)
                }
                guard let self, !Task.isCancelled, self.buildListeners[port]?.pid == pid else { return }
                self.buildListeners[port] = nil
                let ended = self.now()
                self.buildsEnded[port] = ended
                self.buildsEndedPid[port] = pid
                let ranAWhile = ended.timeIntervalSince(opened) >= Self.buildsRetrySoon
                if ranAWhile || heardAny {
                    self.buildsRefused[port] = nil
                } else {
                    let count = self.buildsRefused[port].flatMap { $0.pid == pid ? $0.count : nil } ?? 0
                    self.buildsRefused[port] = (pid, count + 1)
                    if count + 1 >= Self.buildsRefusedLimit { return }
                }
                // Ran a while: the server may have restarted, and one started again by hand takes a while to listen.
                // Not reached while new: it may be getting ready.
                if ranAWhile { self.readSoon(Self.restartRounds) }
                else if isNew { self.readSoon([.seconds(Int(Self.buildsRetrySoon))]) }
            }
            buildListeners[port] = (pid, task)
            buildsEnded[port] = nil
        }
    }

    /// How long after a server's `/events` stream ended it is opened again.
    nonisolated static let buildsRetry: TimeInterval = 30
    /// After a server's stream that ran a while ended, when to read: often for a minute, so one started again is found,
    /// and listened to, within seconds of listening.
    nonisolated static let restartRounds: [Duration] = [3, 6, 10, 15, 20, 30, 45, 60].map { .seconds($0) }
    /// The same while the server is new (`newServer`): it may not have answered yet.
    nonisolated static let buildsRetrySoon: TimeInterval = 3
    /// A server process listened to first this recently is new.
    nonisolated static let newServer: TimeInterval = 60
    /// How many times in a row a server process's `/events` may fail at once, with nothing heard, before it is taken
    /// to have none.
    nonisolated static let buildsRefusedLimit = 3

    /// A build on `port`'s server: the phone that loaded it opens its connections over the next few seconds, so a
    /// round is read after `buildRounds` each, rather than on the loop's own pace. Only of the app's main bundle: a
    /// part of it loaded later (`import()` on a screen) is no load (`PhonesLogic.isMainEntry`).
    func heardBuild(_ built: HeardBuild, port: Int) {
        if let entry = built.entryFile {
            let folder = serverFacts.first { $0.listener.port == port }?.folder
            guard PhonesLogic.isMainEntry(entry, folder: folder) else { return }
        }
        let at = now()
        builds[port, default: [:]][built.platform] = at
        buildStarts[port, default: [:]][built.platform] = min(built.startedAt ?? at, at)
        readSoon(Self.buildRounds)
    }

    /// Reads a round after each of `waits`, rather than on the loop's own pace.
    func readSoon(_ waits: [Duration]) {
        let sleep = sleep
        for wait in waits {
            let number = buildRoundNext
            buildRoundNext += 1
            buildRoundTasks[number] = Task { [weak self] in
                defer { self?.buildRoundTasks[number] = nil }
                do { try await RealClock.sleep(wait, using: sleep) } catch { return }
                guard let self, !Task.isCancelled, self.running else { return }
                self.nap?.cancel()  // ends the loop's wait: it reads at once
            }
        }
    }

    /// After a build, when to read: the app's connections open a few seconds after it, and the second covers a round
    /// that was already running at the first.
    nonisolated static let buildRounds: [Duration] = [.seconds(4), .seconds(10)]

    // MARK: Heartbeat

    /// `niche.json`: this process and the time, so the plugin leaves the band, the toasts and the connect to Niche.
    func writeHeartbeat() {
        guard !isFixture else { return }
        let beat = NicheHeartbeat(pid: ownPID, updatedAt: now().milliseconds)
        do { try PrivateFiles.write(try BuildWatchJSON.encode(beat), to: paths.heartbeat) } catch {
            log?.error("could not write the heartbeat: \(error.localizedDescription, privacy: .public)")
        }
    }
}
