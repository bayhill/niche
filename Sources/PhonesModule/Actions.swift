import Foundation
import NotchCore

extension PhonesModule {
    static let launchTimeout: Duration = .seconds(45)
    static let adbTimeout: Duration = .seconds(20)

    // MARK: The card's buttons

    /// Does what a button on the card says. Slow work runs in a task, so the click returns at once.
    func perform(_ action: CardAction) {
        switch action {
        case .show(let phoneID, let port), .tryAgain(let phoneID, let port):
            guard let phone = snapshot.phones.first(where: { $0.id == phoneID }), beginConnect(phone, to: port) else { return }
            let project = project(forPort: port)
            runAction { await $0.runConnect(phone, to: port, project: project) }
        case .debugBack(let phoneID, let port):
            // The row stays until a session has the request: else the button would vanish and nothing happen.
            guard let session = session(forPort: port) else {
                log?.notice("no session to ask for the debug build on port \(port, privacy: .public)")
                return
            }
            guard send(.debugBack, to: session.sessionID, serial: phoneID, port: port) != nil else { return }
            connects[phoneID] = nil
        case .askFix(let sessionID, let platform):
            guard send(.askFix, to: sessionID, serial: nil, port: nil, platform: platform) != nil else { return }
            dismissBuild(of: sessionID, platform: platform)
        case .dismissBuild(let sessionID, let platform):
            dismissBuild(of: sessionID, platform: platform)
            send(.dismissBuild, to: sessionID, serial: nil, port: nil, platform: platform)
        case .askStart(let sessionID):
            // Only for a session no server serves, and once a minute at most: the line says it was asked meanwhile.
            guard let session = snapshot.sessions.first(where: { $0.sessionID == sessionID }),
                  !snapshot.servers.contains(where: { PhonesLogic.serves($0, session) }),
                  askedToStart[sessionID].map({ now().timeIntervalSince($0) >= PhonesTimers.askedStart }) ?? true,
                  send(.askStart, to: sessionID, serial: nil, port: nil) != nil else { return }
            askedToStart[sessionID] = now()
        case .reload(let port):
            runAction { await $0.reloadServer(port) }
        case .hide(let phoneID):
            hide(phoneID)
        case .disconnect(let phoneID):
            runAction { await $0.disconnect(phoneID) }
        }
    }

    // MARK: Disconnect

    /// `adb disconnect <serial>` for an Android device on adb over Wi‑Fi, then a reading, so it leaves the list at
    /// once. Nothing for any other device: a cable or an iPhone has no such connection to end. Easily undone (`adb
    /// connect`), so it asks nothing first; a refusal is logged, and the next reading shows the device as it is.
    /// A phone paired over Wireless debugging, which adb finds over mDNS and connects to by itself, may be connected
    /// again soon after, and then shows again. Untested, for want of such a phone; stopping that would mean changing
    /// the adb server's own settings, which are not Niche's to change.
    func disconnect(_ phoneID: String) async {
        guard !isFixture, let phone = snapshot.phones.first(where: { $0.id == phoneID }), phone.kind == .android,
              phone.link == .wifi, let adb = await resolvedTools().adb, !Task.isCancelled else { return }
        let result = await runner.run(adb, arguments: ["disconnect", phone.id], timeout: Self.adbTimeout)
        guard !Task.isCancelled else { return }
        if !result.succeeded {
            let text = "\(String(decoding: result.stderr, as: UTF8.self))\n\(result.text)"
            let reason = rules.rawError(text) ?? ""
            log?.notice("adb disconnect failed: \(reason, privacy: .public)")
        }
        await refreshDevices()
    }

    // MARK: Reload on All Devices

    /// `POST /reload` to the app server on `port`: every app on it reloads its code, which sets Fast Refresh up
    /// again. One at a time per port; the line says sent, or not, for a moment after.
    func reloadServer(_ port: Int) async {
        guard !isFixture, PhonesLogic.serverPortRange.contains(port), snapshot.servers.contains(where: { $0.port == port }),
              reloads[port]?.outcome != .sending else { return }
        reloads[port] = ReloadRecord(at: now(), outcome: .sending)
        let sent = await metro.reload(port: port)
        guard !Task.isCancelled else {
            reloads[port] = nil
            return
        }
        let at = now()
        reloads[port] = ReloadRecord(at: at, outcome: sent ? .sent : .failed)
        guard sent else {
            log?.notice("reload on port \(port, privacy: .public) was not taken")
            return
        }
        // Every app on it loads its code again, which sets Fast Refresh up anew.
        reloadedAt[port] = at
        presence = PhonesLogic.settled(presence, port: port)
        settleShown { $0.livePort == port }
    }

    /// Clears `needsReload` and `cameBack` at once on the phones shown that `matches` picks, without waiting for a
    /// reading.
    func settleShown(_ matches: (Phone) -> Bool) {
        guard snapshot.phones.contains(where: { matches($0) && ($0.needsReload || $0.cameBack) }) else { return }
        var next = snapshot
        for index in next.phones.indices where matches(next.phones[index]) { next.phones[index].settle() }
        Motion.animate(Motion.morph) { snapshot = next }
    }

    /// Keeps one build of a session off the card and the wing: the one on `platform`, or the session's most recent
    /// one when `platform` is `nil`. Its other build stays.
    private func dismissBuild(of sessionID: String, platform: SessionFile.Build.Platform?) {
        guard let session = snapshot.sessions.first(where: { $0.sessionID == sessionID }) else { return }
        let builds = session.allBuilds
        if let build = platform.map({ p in builds.first { $0.platform == p } }) ?? builds.last {
            dismissed.insert(session.buildKey(build))
        }
        updateActivity()
    }

    /// The session whose app a port's server runs (`PhonesLogic.project(of:sessions:)`), or `nil`.
    func session(forPort port: Int) -> SessionFile? {
        guard let server = snapshot.servers.first(where: { $0.port == port }) else { return nil }
        return PhonesLogic.project(of: server, sessions: snapshot.sessions)
    }

    /// The app a port's server runs: its session's, else the one its folder's package.json names (no plugin
    /// needed), else `nil`.
    func project(forPort port: Int) -> AppProject? {
        guard let server = snapshot.servers.first(where: { $0.port == port }) else { return nil }
        return AppProject.of(server, sessions: snapshot.sessions)
    }

    // MARK: Connect

    /// Restarts the app on a phone, pointed at the app server on `port`. Stays `connecting` while the launch runs and
    /// then up to 30 s until the app shows up on that server, or fails with the reason in the card's words.
    /// - Parameter session: the session whose app to start; by default the app the server runs.
    func connect(_ phone: Phone, to port: Int, for session: SessionFile? = nil) async {
        guard beginConnect(phone, to: port) else { return }
        await runConnect(phone, to: port, project: session.map(AppProject.init(session:)) ?? project(forPort: port))
    }

    /// Notes a Connect as under way, unless one to this phone already is (one at a time: further presses do nothing
    /// until it settles) or the port is no app server's.
    func beginConnect(_ phone: Phone, to port: Int) -> Bool {
        guard PhonesLogic.serverPortRange.contains(port), !inFlight.contains(phone.id) else { return false }
        inFlight.insert(phone.id)
        let before = (targetsByPort[port] ?? []).map(\.id)
        connects[phone.id] = ConnectRecord(
            phoneID: phone.id, status: .connecting, port: port, at: now(), idsBefore: before, isLaunching: true
        )
        return true
    }

    /// The Connect itself, after `beginConnect`. The wait for the app starts when the launch command returns.
    func runConnect(_ phone: Phone, to port: Int, project: AppProject?) async {
        defer { inFlight.remove(phone.id) }
        // The apps on the server now, read afresh: the one that turns up after the restart is this phone's.
        if let list = await metro.list(port: port), !Task.isCancelled {
            connects[phone.id]?.idsBefore = rules.targets(list).map(\.id)
        }
        let before = connects[phone.id]?.idsBefore ?? []
        let outcome: ConnectOutcome
        if let project {
            switch phone.kind {
            case .iPhone, .iPad: outcome = await connectApple(phone, to: port, project: project)
            case .android: outcome = await connectAndroid(phone, to: port, project: project)
            }
        } else if snapshot.servers.contains(where: { $0.port == port }) {
            outcome = .failed(error: PhonesCopy.unknownServer)
        } else {
            outcome = .failed(error: PhonesCopy.serverStopped)
        }
        // Stopped meanwhile: what the Connect did is no longer shown, and nothing further is learned from it.
        guard !Task.isCancelled else {
            connects[phone.id] = nil
            return
        }
        switch outcome {
        case .sent:
            let at = now()
            connects[phone.id] = ConnectRecord(phoneID: phone.id, status: .connecting, port: port, at: at, idsBefore: before)
            sentTo[phone.id] = SentRecord(port: port, at: at)
            // The app restarted: whatever its server did to it before is over. Only once the launch went through: a
            // launch that failed (a locked phone) left the app as it was.
            restartedAt[phone.id] = at
            presence = PhonesLogic.settled(presence, phoneID: phone.id)
            settleShown { $0.id == phone.id }
        case .failed(let error, let detail, let isRelease):
            log?.notice("connect to port \(port, privacy: .public) failed: \(detail ?? error, privacy: .public)")
            connects[phone.id] = ConnectRecord(
                phoneID: phone.id, status: .failed, port: port, at: now(), error: error, detail: detail, isRelease: isRelease,
                idsBefore: before
            )
        }
    }

    enum ConnectOutcome: Equatable {
        case sent
        case failed(error: String, detail: String? = nil, isRelease: Bool = false)
    }

    /// `devicectl device process launch --terminate-existing … -- -RCT_jsLocation <mac>.local:<port>`: the app looks
    /// for its server by the Mac's Bonjour name, which any network lets the phone reach.
    private func connectApple(_ phone: Phone, to port: Int, project: AppProject) async -> ConnectOutcome {
        guard let host = snapshot.macName else { return .failed(error: PhonesCopy.noMacName) }
        let key = project.name.map { AppKey(phoneID: phone.id, project: $0) }
        var bundleID = project.apps.ios.flatMap { PhonesLogic.isBundleID($0) ? $0 : nil } ?? key.flatMap { appIDs[$0] }
        if bundleID == nil, let key {
            let apps = await runner.run(
                ToolPaths.xcrun,
                arguments: ["devicectl", "device", "info", "apps", "--device", phone.id, "--json-output", "/dev/stdout"],
                timeout: Self.launchTimeout
            )
            bundleID = (apps.succeeded ? rules.appleBundleID(apps.stdout, key.project) : nil).flatMap { PhonesLogic.isBundleID($0) ? $0 : nil }
            if let bundleID { appIDs[key] = bundleID }
        }
        guard let bundleID else { return .failed(error: PhonesCopy.unknownApp) }
        guard !Task.isCancelled else { return .failed(error: PhonesCopy.unknownApp) }
        let result = await runner.run(
            ToolPaths.xcrun,
            arguments: [
                "devicectl", "device", "process", "launch", "--terminate-existing", "--device", phone.id, bundleID,
                "--", "-RCT_jsLocation", "\(host):\(port)",
            ],
            timeout: Self.launchTimeout
        )
        guard result.succeeded else {
            let text = "\(String(decoding: result.stderr, as: UTF8.self))\n\(result.text)"
            return .failed(error: rules.connectErrorDevicectl(result.timedOut ? "timed out" : text), detail: rules.rawError(text))
        }
        return .sent
    }

    /// adb: the release-copy check first (a release copy never asks a server), then `reverse` for 8081, the port
    /// and the port the build was made for, then a cold start from the launcher.
    private func connectAndroid(_ phone: Phone, to port: Int, project: AppProject) async -> ConnectOutcome {
        guard let adb = await resolvedTools().adb else { return .failed(error: PhonesCopy.noAdb) }
        let runner = runner
        // Once stopped, no further step runs: each answers as failed, and the Connect ends.
        func adbRun(_ arguments: [String]) async -> CommandResult {
            guard !Task.isCancelled else { return CommandResult(status: -1) }
            return await runner.run(adb, arguments: ["-s", phone.id] + arguments, timeout: Self.adbTimeout)
        }
        func failure(_ result: CommandResult) -> ConnectOutcome {
            let text = "\(String(decoding: result.stderr, as: UTF8.self))\n\(result.text)"
            return .failed(error: rules.connectErrorAdb(text), detail: rules.rawError(text))
        }
        let key = project.name.map { AppKey(phoneID: phone.id, project: $0) }
        var package = project.apps.android.flatMap { PhonesLogic.isAndroidPackage($0) ? $0 : nil } ?? key.flatMap { appIDs[$0] }
        if package == nil, let key {
            // Third-party apps only: the project's app is never a system one.
            let listed = await adbRun(["shell", "pm", "list", "packages", "-3"])
            package = (listed.succeeded ? rules.androidPackage(listed.text, key.project) : nil)
                .flatMap { PhonesLogic.isAndroidPackage($0) ? $0 : nil }
            if let package { appIDs[key] = package }
        }
        guard let package else { return .failed(error: PhonesCopy.unknownApp) }

        let info = await adbRun(["shell", "dumpsys", "package", package])
        if info.succeeded, rules.isReleaseCopy(info.text) {
            return .failed(error: PhonesCopy.releaseCopy, isRelease: true)
        }
        var appPorts = [8081]
        for extra in [port, PhonesLogic.serverPort(project.apps.androidPort)].compactMap({ $0 }) where !appPorts.contains(extra) {
            appPorts.append(extra)
        }
        for appPort in appPorts {
            let reversed = await adbRun(["reverse", "tcp:\(appPort)", "tcp:\(port)"])
            if !reversed.succeeded { return failure(reversed) }
        }
        _ = await adbRun(["shell", "am", "force-stop", package])
        let started = await adbRun(["shell", "monkey", "-p", package, "-c", "android.intent.category.LAUNCHER", "1"])
        return started.succeeded ? .sent : failure(started)
    }

    /// When a session's iOS build turns done, its phone is connected to the session's server, once per
    /// build and only within two minutes of the build's end. Builds already done at the first reading are left alone,
    /// and an Android build beside it changes nothing.
    func autoConnectAfterInstall() {
        let at = now()
        for session in snapshot.sessions where session.isAppFolder {
            guard let build = session.allBuilds.first(where: { $0.platform == .iOS }), build.status == .done,
                  let ended = build.endedDate, !autoConnected.contains(session.buildKey(build)) else { continue }
            let key = session.buildKey(build)
            guard at.timeIntervalSince(ended) < PhonesTimers.autoConnect else {
                autoConnected.insert(key)
                continue
            }
            let port = PhonesLogic.servingPort(for: session, servers: snapshot.servers) ?? build.port
            guard let port, let phone = rules.buildTarget(build.platform, build.target, snapshot.phones), phone.link != .off,
                  !inFlight.contains(phone.id) else {
                continue  // The phones or the server may not be read yet, or a Connect is running: the next round tries again.
            }
            autoConnected.insert(key)
            log?.info("connecting after an iOS install, port \(port, privacy: .public)")
            runAction { await $0.connect(phone, to: port, for: session) }
        }
    }

    // MARK: Requests

    /// Leaves a request for one session's plugin: `requests/<sessionId>/<ms>-<rand>.json`, 0600 in a 0700 folder.
    /// - Parameter platform: which of the session's builds is meant, for `ask-fix` and `dismiss-build`.
    @discardableResult
    func send(
        _ kind: BuildWatchRequest.Kind, to sessionID: String, serial: String?, port: Int?,
        platform: SessionFile.Build.Platform? = nil
    ) -> URL? {
        guard !isFixture, Self.isSafeName(sessionID) else { return nil }
        let at = now().milliseconds
        let request = BuildWatchRequest(kind: kind, serial: serial, port: port, platform: platform, at: at)
        let nonce = String(UInt32.random(in: 0...UInt32.max), radix: 36)
        let url = paths.request(for: sessionID, at: at, nonce: nonce)
        do {
            try PrivateFiles.write(try BuildWatchJSON.encode(request), to: url)
            return url
        } catch {
            log?.error("could not leave a \(kind.rawValue, privacy: .public) request: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// A session id that is safe as one folder name.
    nonisolated static func isSafeName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && name.allSatisfy { $0.isLetter || $0.isNumber || "-_.".contains($0) }
    }
}
