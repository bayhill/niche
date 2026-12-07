import Foundation
import NotchCore

/// A server's folder and that folder's branch, read once per server process (the branch again every slow round).
struct FolderFacts: Sendable, Equatable {
    var folder: String?
    var branch: String?
    /// The React Native app in the folder, from its package.json.
    var project: String?
}

/// What the last round read about live connections, for telling a dead connection from a live one.
struct LinkFacts: Sendable, Equatable {
    /// `lsof -sTCP:ESTABLISHED`, or `nil` when it, or the Mac's addresses, could not be read or were not needed (then
    /// any listed app counts as live).
    var established: String?
    var addresses = MacAddresses()
    /// The Mac's network interfaces to each kind on the cable, apart: an iPad's cable never vouches for an iPhone.
    var cableInterfaces: [PhoneKind: Set<String>] = [:]
    var usb: Set<PhoneKind> = []
}

/// What one device round learned about a listener on 8081–8099.
struct ServerFacts: Sendable, Equatable {
    var listener: Listener
    var folder: String?
    var branch: String?
    var project: String?
    /// `pid → parent` for the server and its ancestors.
    var parents: [Int32: Int32]
    /// The owner marker's text (`"<starter pid> <claude pid>"`), when there is one for the port.
    var marker: String?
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
    /// Where older plugins left owner markers (`/tmp`), read when `servers/<port>.owner` is missing.
    var legacyMarkers: URL
    /// A folder's React Native app name.
    var readProject: @Sendable (String) -> String?
    /// When the round runs.
    var at: Date
    /// What the last rounds saw of each phone on each server.
    var presence: [String: [Int: Presence]]
    /// Phone id → when Niche last restarted its app, or a build last installed to it.
    var freshStarts: [String: Date]
    /// Port → when its server last took a reload from Niche.
    var reloadedAt: [Int: Date]
    /// Port → the Android packages its project's app may be, for asking a phone whether that app runs.
    var androidPackages: [Int: [String]]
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
    /// With `livePort`, `needsReload` and `cameBack` set.
    var phones: [Phone]
    /// The ports something listens on, as lsof answered this round; `nil` when it did not answer.
    var listening: Set<Int>? = nil
}

extension PhonesModule {
    /// devicectl takes most of a second: read again only this often, or when the USB set changes.
    nonisolated static let slowInterval: TimeInterval = 10
    nonisolated static let commandTimeout: Duration = .seconds(15)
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
        let at = now()
        let input = RoundInput(
            tools: tools, lastListeners: serverFacts.map(\.listener), folders: folders, memory: metroMemory, lastUSB: lastUSB,
            appleDue: appleReadAt.map { at.timeIntervalSince($0) >= Self.slowInterval } ?? true, apple: apple,
            needsMacName: snapshot.macName == nil, learned: learned ?? [:], pending: pendingConnects(at: at), paths: paths,
            legacyMarkers: legacyMarkers, readProject: readProject, at: at, presence: presence, freshStarts: freshStarts(),
            reloadedAt: reloadedAt, androidPackages: androidPackages()
        )
        var round = await Self.readRound(input, runner: runner, metro: metro, processes: processes, rules: rules)
        // A reload or a restart that landed while the round ran is newer than what the round read.
        for (port, reloaded) in reloadedAt where reloaded >= at {
            round.presence = PhonesLogic.settled(round.presence, port: port)
            for index in round.phones.indices where round.phones[index].livePort == port { round.phones[index].settle() }
        }
        for (phoneID, restarted) in restartedAt where restarted >= at {
            round.presence = PhonesLogic.settled(round.presence, phoneID: phoneID)
            for index in round.phones.indices where round.phones[index].id == phoneID { round.phones[index].settle() }
        }

        folders = round.folders
        serverFacts = round.servers
        targetsByPort = round.targetsByPort
        metroMemory = round.memory
        links = round.links
        apple = round.apple
        presence = round.presence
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
        if let listening = round.listening { await Self.pruneServers(paths: paths, listening: listening, now: at) }
    }

    /// Removes a port's `servers/<port>.owner` and `.log` once nothing listens on the port and both are over a day
    /// old: a server that stopped. Never while something listens there (its owner is read from the marker, and a quiet
    /// server's log is old), nor for a server just started (its files are new). `listening` must be lsof's answer
    /// this round, never a guess.
    @concurrent nonisolated static func pruneServers(paths: BuildWatchPaths, listening: Set<Int>, now: Date) async {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: paths.servers.path) else { return }
        let ports = Set(names.compactMap { name -> Int? in
            guard name.hasSuffix(".owner") || name.hasSuffix(".log") else { return nil }
            return Int(name.split(separator: ".").first ?? "")
        })
        for port in ports where !listening.contains(port) {
            let files = [paths.ownerMarker(port: port), paths.serverLog(port: port)]
            let isOld = files.allSatisfy { url in
                guard let modified = (try? fm.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date else {
                    return !fm.fileExists(atPath: url.path)
                }
                return now.timeIntervalSince(modified) > PhonesTimers.sessionKeep
            }
            if isOld { for url in files { try? fm.removeItem(at: url) } }
        }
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
                guard let ended = build.endedDate, let phone = rules.buildTarget(build.platform, build.target, snapshot.phones) else { continue }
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
        if wasSlow {
            let list = await runner.run(ToolPaths.xcrun, arguments: ["devicectl", "list", "devices"], timeout: timeout)
            if list.succeeded { apple = rules.appleDevices(list.text) }
            xcodeMissing = PhonesLogic.xcodeIsMissing(
                status: list.status, stderr: String(decoding: list.stderr, as: UTF8.self), timedOut: list.timedOut
            )
            for (pid, facts) in folders {
                folders[pid]?.branch = await branch(of: facts.folder, git: input.tools.git, runner: runner)
            }
        }
        for listener in listeners where folders[listener.pid] == nil {
            let folder = processes.workingDirectory(of: listener.pid)
            folders[listener.pid] = FolderFacts(
                folder: folder, branch: await branch(of: folder, git: input.tools.git, runner: runner),
                project: folder.flatMap(input.readProject)
            )
        }
        var macName: String?
        if input.needsMacName {
            let local = await runner.run(ToolPaths.scutil, arguments: ["--get", "LocalHostName"], timeout: timeout)
            let name = local.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if local.succeeded, !name.isEmpty { macName = "\(name.lowercased()).local" }
        }

        var phones = rules.phones(apple, adbText.map { rules.androidDevices($0) } ?? [], usb)
        // Whether a connection is still alive matters only with a phone to match and a server to match it on.
        var links = LinkFacts(usb: usb)
        if phones.contains(where: { $0.link != .off }), !targetsByPort.isEmpty {
            async let ifconfig = runner.run(ToolPaths.ifconfig, arguments: [], timeout: timeout)
            async let established = runner.run(ToolPaths.lsof, arguments: establishedArguments, timeout: timeout)
            async let tree = runner.run(ToolPaths.ioreg, arguments: ["-w0", "-t", "-r", "-c", "IONetworkInterface"], timeout: timeout)
            let (ifconfigText, establishedText, treeText) = await (ifconfig, established, tree)
            links = linkFacts(established: establishedText, ifconfig: ifconfigText, tree: treeText, usb: usb, rules: rules)
        }

        // Who is live where: a Connect's new app id on its port is that phone's.
        let learned = rules.learnIDs(input.learned, input.pending, targetsByPort, phones)
        let known = rules.targetOwners(learned)
        // Only this round's answers are sightings; a server that missed one keeps what it said for the card alone.
        let presence = PhonesLogic.presence(
            input.presence, phones: phones, answered: answered,
            listeners: Dictionary(listeners.map { ($0.port, $0.pid) }, uniquingKeysWith: { first, _ in first }),
            known: known, freshStarts: input.freshStarts, reloads: input.reloadedAt, now: input.at
        )
        for index in phones.indices {
            var ports = rules.livePorts(
                phones[index], targetsByPort, known, links.established, links.addresses, links.cableInterfaces, links.usb
            )
            if phones[index].kind == .android, !phones[index].needsApproval, !ports.isEmpty, let adb = input.tools.adb {
                ports = await androidLivePorts(ports, phone: phones[index], adb: adb, packages: input.androidPackages, runner: runner)
            }
            let live = PhonesLogic.freshestPort(ports, presence: presence[phones[index].id] ?? [:])
            phones[index].livePort = live
            let seen = live.flatMap { presence[phones[index].id]?[$0] }
            phones[index].needsReload = seen?.needsReload ?? false
            phones[index].cameBack = seen?.cameBack ?? false
        }

        let servers = listeners.map { listener in
            let facts = folders[listener.pid]
            // The per-user marker first; else one an older plugin left in /tmp (kept for one release while plugins
            // update: a server started then keeps its owner).
            let marker = (try? String(contentsOf: input.paths.ownerMarker(port: listener.port), encoding: .utf8))
                ?? legacyMarker(BuildWatchPaths.legacyOwnerMarker(port: listener.port, in: input.legacyMarkers))
            return ServerFacts(
                listener: listener, folder: facts?.folder, branch: facts?.branch, project: facts?.project,
                parents: processes.ancestry(of: listener.pid),
                marker: marker, answers: targetsByPort[listener.port] != nil
            )
        }
        return RoundResult(
            folders: folders, servers: servers, targetsByPort: targetsByPort, memory: memory,
            usb: usb, wasSlow: wasSlow, apple: apple, xcodeMissing: xcodeMissing, links: links, macName: macName, learned: learned,
            presence: presence, phones: phones, listening: listenRead ? Set(listeners.map(\.port)) : nil
        )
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
        established: CommandResult, ifconfig: CommandResult, tree: CommandResult, usb: Set<PhoneKind>, rules: PhonesRules
    ) -> LinkFacts {
        let tableRead = PhonesLogic.lsofAnswered(status: established.status, output: established.text, timedOut: established.timedOut)
        let addressesRead = ifconfig.succeeded && !ifconfig.text.isEmpty
        return LinkFacts(
            established: tableRead && addressesRead ? established.text : nil,
            addresses: addressesRead ? rules.macAddresses(ifconfig.text) : MacAddresses(),
            cableInterfaces: rules.cableInterfaces(tree.text).mapValues { Set($0) },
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
        // A failed Connect, or one whose wait ran out, says so for two minutes.
        connects = connects.filter { _, record in
            if record.isLaunching { return true }
            let shownFor = at.timeIntervalSince(record.at) - (record.status == .connecting ? PhonesTimers.connect : 0)
            return shownFor <= PhonesTimers.failedConnect
        }

        let next = Snapshot(
            phones: phones, servers: servers(sessions: snapshot.sessions), sessions: snapshot.sessions,
            macName: macName, missingTools: missingTools, checkedAt: at
        )
        settleStarts(servers: next.servers, sessions: next.sessions)
        publish(next)
    }

    /// Start one is over when anything answers on its port, or once the session is served; until then it notes
    /// whether anything listens there yet (a server bundling for its first answer).
    func settleStarts(servers: [AppServer], sessions: [SessionFile]) {
        for (sessionID, start) in starts {
            let session = sessions.first { $0.sessionID == sessionID }
            let isServed = session.map { s in servers.contains { PhonesLogic.serves($0, s) } } ?? false
            guard let port = start.port, start.error == nil else {
                if isServed { starts[sessionID] = nil }
                continue
            }
            if isServed || serverFacts.contains(where: { $0.listener.port == port && $0.answers }) {
                starts[sessionID] = nil
            } else {
                starts[sessionID]?.isListening = serverFacts.contains { $0.listener.port == port }
            }
        }
    }

    /// The app servers, each with its owner among the app-folder `sessions`.
    func servers(sessions: [SessionFile]) -> [AppServer] {
        let sessions = sessions.filter(\.isAppFolder)
        return serverFacts.filter(\.answers).map { facts in
            AppServer(
                port: facts.listener.port, pid: facts.listener.pid, folder: facts.folder, branch: facts.branch,
                ownerSessionID: rules.owner(facts.listener, facts.folder, facts.parents, facts.marker, sessions),
                projectName: facts.project, apps: targetsByPort[facts.listener.port]?.count ?? 0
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

    /// An owner marker an older plugin left in the shared /tmp, only when this user wrote it: anyone can make a file
    /// there.
    nonisolated static func legacyMarker(_ url: URL) -> String? {
        guard let owner = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.ownerAccountID] as? NSNumber,
              owner.uint32Value == getuid() else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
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
        log?.info("adb \(found.adb == nil ? "not found" : "found", privacy: .public), npx \(found.npx == nil ? "not found" : "found", privacy: .public)\(shell, privacy: .public)")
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
        let (sessions, otherVersions) = await Self.loadSessions(folder: paths.sessions, now: now(), processes: processes)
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
            var next = snapshot
            next.sessions = sessions
            next.servers = servers(sessions: sessions)
            Motion.animate(Motion.morph) { snapshot = next }
            settleStarts(servers: next.servers, sessions: sessions)
            readSoonerIfDue()
        }
        updateActivity()
        autoConnectAfterInstall()
    }

    /// The fresh session files in `folder`: `updatedAt` under 60 s old, the session's process alive (or not named),
    /// and `sessionId` the file's own name. Files over a day old are deleted, and so are temporary files (`*.tmp`) a
    /// write left behind; anything unreadable is skipped, and so is a file of another contract version, whose version
    /// is returned in `otherVersions`.
    @concurrent nonisolated static func loadSessions(
        folder: URL, now: Date, processes: any ProcessTableReading
    ) async -> (sessions: [SessionFile], otherVersions: Set<Int>) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return ([], []) }
        var sessions: [SessionFile] = []
        var otherVersions: Set<Int> = []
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
        return (sessions, otherVersions)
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

    /// The wing: assigned only when it changes. While two or more builds take turns, ticks on each turn.
    func updateActivity() {
        let at = now()
        let activity = PhonesActivity.make(sessions: snapshot.sessions, dismissed: dismissed, now: at)
        if activity != liveActivity { liveActivity = activity }
        let turns = PhonesActivity.turns(sessions: snapshot.sessions, dismissed: dismissed, now: at)
        if turns < 2 {
            turnTask?.cancel(); turnTask = nil
        } else if turnTask == nil, !isFixture {
            startTurns()
        }
    }

    /// Wakes at each turn's start (`PhonesTurns`) and updates the wing, until fewer than two builds take turns.
    /// Only one runs; nothing ticks with one build or none.
    private func startTurns() {
        let sleep = sleep, now = now
        turnTask = Task { [weak self] in
            // A little past the boundary, so an early wake never lands on the turn before.
            let wait = PhonesTurns.untilNext(after: now()) + 0.02
            do { try await RealClock.sleep(.milliseconds(Int(wait * 1000)), using: sleep) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.turnTask = nil
            self.updateActivity()  // Waits for the next turn while two or more still take turns.
        }
    }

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
