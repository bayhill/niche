import Foundation
import NotchCore
import NotchCoreTesting
import Testing
@testable import PhonesModule

/// The page's model, and the module without the Claude Code plugin.
@Suite("Phones page")
@MainActor
struct PhonesPageTests {
    let now = Date(timeIntervalSince1970: 1_764_763_200)

    /// Two sessions each with a build, three servers (one in a folder no session works in), four phones.
    private func busy() -> Snapshot {
        let failed = SessionFile.Build(
            platform: .android, target: "Pixel 8", phase: "Failed", status: .failed, startedAt: ms(now) - 95_000,
            endedAt: ms(now) - 10_000, error: "error: INSTALL_FAILED_INSUFFICIENT_STORAGE", errorKind: .phoneFull, port: 8081
        )
        let running = SessionFile.Build(
            platform: .iOS, target: "Åsa's iPhone", phase: "Compiling", status: .running, startedAt: ms(now) - 42_000,
            estimateMs: 150_000, progress: 0.28, port: 8082
        )
        let sessions = [
            SessionFile(sessionID: "s1", cwd: "/w/harbour-app", branch: "HB-1204-tidy-the-settings", projectName: "harbour-app",
                        isAppFolder: true, updatedAt: ms(now), build: running),
            SessionFile(sessionID: "s2", cwd: "/w/harbour-app-main", branch: "develop", projectName: "harbour-app",
                        isAppFolder: true, updatedAt: ms(now), build: failed),
            SessionFile(sessionID: "s3", cwd: "/w/harbour-app-review", branch: "HB-1210-new-onboarding", isAppFolder: true,
                        updatedAt: ms(now)),
        ]
        let servers = [
            AppServer(port: 8081, pid: 1, folder: "/w/harbour-app-main", branch: "develop", ownerSessionID: "s2"),
            AppServer(port: 8082, pid: 2, folder: "/w/harbour-app", branch: "HB-1204-tidy-the-settings", ownerSessionID: "s1"),
            AppServer(port: 8085, pid: 3, folder: "/w/lighthouse", branch: "main", projectName: "lighthouse"),
        ]
        let phones = [
            Phone(name: "Åsa's iPhone", kind: .iPhone, id: "U1", link: .cable, livePort: 8082),
            Phone(name: "Pixel 8", kind: .android, id: "P1", link: .wifi, livePort: 8081),
            Phone(name: "SM S911B", kind: .android, id: "R1", link: .cable),
            Phone(name: "iPad", kind: .iPad, id: "U2", link: .off),
        ]
        return Snapshot(phones: phones, servers: servers, sessions: sessions, macName: "m.local", checkedAt: now)
    }

    @Test func thePageListsEveryPhoneBuildAndServer() {
        let page = PhonesPageModel(snapshot: busy(), connects: [:], dismissed: [], now: now, rules: .standard)
        // Every phone in reach; the iPad, out of reach, is left out.
        #expect(page.connected.map(\.title) == ["Åsa's iPhone", "Pixel 8", "SM S911B"])
        // A phone on none of three servers: one Show menu of all three, however many there are.
        #expect(page.connected[2].buttons.isEmpty && page.connected[2].choices.map(\.title) == ["develop", "HB-1204", "main"])
        // A build that ended keeps its line, with its reason and its buttons; a running one shows once, in the row of
        // the server it builds for.
        #expect(page.builds.map(\.id) == ["s2/Android"])
        #expect(page.builds[0].line.state == .failed && page.builds[0].row?.detail == PhonesCopy.buildError(.phoneFull))
        #expect(page.builds[0].row?.buttons.map(\.title) == ["Ask Claude to Fix It"])
        #expect(page.builds[0].row?.id == "build-s2-Android")
        // Each server under the name its phones' rows use, with what builds for it, its port, and its folder's app
        // when no session names it. Who is live on it is the phone's row's to say.
        #expect(page.servers.map(\.title) == ["develop", "HB-1204", "main"])
        #expect(page.servers[0].detail == "port 8081" && page.servers[0].tone == .live, "its build failed")
        // A build says only whom it is for, and how long it has run beside the name: no phase, no estimate.
        // While it builds, the port is on the build's line and the branch alone under it.
        #expect(page.servers[1].building == ["Building for Åsa's iPhone, port 8082"] && page.servers[1].elapsed == "0:42")
        #expect(page.servers[1].detail == "" && page.servers[0].elapsed == nil, "no branch beyond its name")
        #expect(page.servers[1].builds.map(\.text) == ["iOS for Åsa's iPhone · 0:42"])
        #expect(page.servers[1].tone == .working && page.servers[1].builds.first?.canDismiss == false)
        #expect(page.servers[0].builds.isEmpty && page.servers[2].builds.isEmpty)
        #expect(page.servers[2].detail == "port 8085 · lighthouse" && page.servers[2].tone == .off)
        #expect(page.pluginNote == nil && page.emptyTitle == nil)
        #expect(page.phoneCount == "3 devices" && page.serverCount == "3 dev servers")
    }

    /// A live session whose plugin this Niche cannot read is not left out unexplained: older ones are to restart, newer
    /// ones need Niche updated.
    @Test func aSessionWithAnotherPluginVersionIsExplained() {
        func page(_ versions: [Int]) -> PhonesPageModel {
            PhonesPageModel(
                snapshot: Snapshot(checkedAt: now, otherPluginVersions: versions), connects: [:], dismissed: [],
                now: now, rules: .standard
            )
        }
        func note(_ versions: [Int]) -> String? { page(versions).pluginNote }
        #expect(!page([0]).isFirstRun, "the column shows the note, not the guide in its place")
        #expect(page([]).isFirstRun)
        #expect(note([0]) == "A Claude Code session runs an older build-watch plugin. Restart it to see its builds here.")
        #expect(note([2, 2]) == "2 Claude Code sessions run a newer build-watch plugin than this Niche. Update Niche to see their builds here.")
        #expect(note([0, 2])?.contains("Restart it") == true && note([0, 2])?.contains("Update Niche") == true)
        #expect(note([]) == PhonesCopy.pluginNote, "none out of step: what the plugin would add, as before")
    }

    /// A restart updates an older plugin only when Niche keeps the copy Claude Code loads; otherwise the note says
    /// what to do first.
    @Test func anOlderPluginThatARestartWontUpdateSaysWhatWill() {
        func note(_ versions: [Int], _ fix: PhonesCopy.OlderPluginFix) -> String? {
            PhonesPageModel(
                snapshot: Snapshot(checkedAt: now, otherPluginVersions: versions), connects: [:], dismissed: [],
                now: now, rules: .standard, olderPluginFix: fix
            ).pluginNote
        }
        #expect(note([0], .setUp) == "A Claude Code session runs an older build-watch plugin. Set up build tracking in Niche\u{2019}s Test devices settings, then restart it to see its builds here.")
        #expect(note([0, 0], .removeOldFolder) == "2 Claude Code sessions run an older build-watch plugin. They come from a folder named in CLAUDE_CODE_PLUGIN_DIRS: remove it from there (in ~/.claude/settings.json or your shell), then restart them to see their builds here.")
        #expect(note([0], .removeOldFolder)?.contains("plugin. It comes from") == true)
        #expect(note([2], .setUp)?.contains("Update Niche") == true, "a newer plugin still needs Niche updated")
    }

    @Test func withoutThePluginThePageSaysWhatItWouldAdd() {
        let phones = [
            Phone(name: "Åsa's iPhone", kind: .iPhone, id: "U1", link: .wifi, livePort: 8081),
            Phone(name: "SM S911B", kind: .android, id: "R1", link: .cable),
        ]
        let servers = [AppServer(port: 8081, pid: 1, folder: "/w/harbour-app", branch: "main", projectName: "harbour-app")]
        let release = ["R1": ConnectRecord(phoneID: "R1", status: .failed, port: 8081, at: now, error: PhonesCopy.releaseCopy, isRelease: true)]
        let page = PhonesPageModel(
            snapshot: Snapshot(phones: phones, servers: servers, checkedAt: now), connects: release, dismissed: [],
            now: now, rules: .standard
        )
        #expect(page.pluginNote == PhonesCopy.pluginNote)
        #expect(page.builds.isEmpty)
        // A release copy: said, with Run as on a phone not live, for once a debug build is on it or another project;
        // the tooltip says what to do, once.
        #expect(page.connected[1].detail == PhonesCopy.releaseLine && page.connected[1].buttons.isEmpty)
        #expect(page.connected[1].menuTitle == PhonesCopy.run && page.connected[1].runsAtOnce)
        #expect(page.connected[1].help == PhonesCopy.Help.releaseCopy && page.connected[1].mark == .dot(.problem, pulsing: false))
        let card = PhonesCardModel(
            snapshot: Snapshot(phones: phones, servers: servers, checkedAt: now), connects: release, dismissed: [],
            now: now, rules: .standard
        )
        #expect(card.rows[1].buttons.isEmpty)

        let empty = PhonesPageModel(snapshot: .empty(at: now), connects: [:], dismissed: [], now: now, rules: .standard)
        #expect(empty.emptyTitle == PhonesCopy.empty(missing: []).title && empty.connected.isEmpty)
        #expect(empty.servers.isEmpty)
        #expect(empty.phoneCount == nil && empty.serverCount == nil)
    }

    // MARK: A server in the wrong folder

    /// A dev server started in its app's ios folder may not build: its row says where it is, by the folder's name
    /// rather than the app's package name, in the problem colour, and its tooltip says what to do. One in the app's own
    /// folder says nothing of the kind.
    @Test func aServerInItsAppsNativeFolderIsFlagged() {
        let servers = [
            AppServer(port: 8081, pid: 1, folder: "/w/mobile/ios", branch: "develop", appAbove: "@acme/harbour"),
            AppServer(port: 8082, pid: 2, folder: "/w/mobile", branch: "develop", projectName: "@acme/harbour"),
        ]
        let page = PhonesPageModel(
            snapshot: Snapshot(servers: servers, checkedAt: now), connects: [:], dismissed: [], now: now, rules: .standard
        )
        #expect(page.servers[0].detail == "port 8081 · in mobile/ios")
        #expect(page.servers[0].tone == .problem)
        #expect(page.servers[0].help == PhonesCopy.Help.inNativeFolder("ios", port: 8081, of: "mobile"))
        #expect(page.servers[0].help?.hasPrefix("Started in mobile/ios,") == true)
        #expect(page.servers[0].help?.contains("start it again from the mobile folder, on port 8081") == true)
        #expect(page.servers[1].detail == "port 8082 · @acme/harbour" && page.servers[1].help == nil)

        // A phone live on it: its code built after all, so live, still said where it runs.
        let phone = Phone(name: "Pixel 8", kind: .android, id: "P1", link: .cable, livePort: 8081)
        let live = PhonesPageModel(
            snapshot: Snapshot(phones: [phone], servers: servers, checkedAt: now), connects: [:], dismissed: [], now: now,
            rules: .standard
        )
        #expect(live.servers[0].tone == .live && live.servers[0].detail == page.servers[0].detail)

        // The widget: said there too, in the problem colour, not among the ready; live again once a phone is on it.
        func card(_ phones: [Phone]) -> PhonesCardModel.ServerLine? {
            PhonesCardModel(snapshot: Snapshot(phones: phones, servers: servers, checkedAt: now), connects: [:],
                            dismissed: [], now: now, rules: .standard).servers
        }
        #expect(card([])?.text == "develop in mobile/ios · Ready to run: develop")
        #expect(card([])?.tone == .problem)
        // Its tooltip lists only the server that is ready, then the warning: not the misplaced one as ready too.
        #expect(card([])?.help == PhonesCopy.Help.ready(["develop on 8082"]) + "\n"
            + PhonesCopy.Help.inNativeFolder("ios", port: 8081, of: "mobile"))
        #expect(card([phone])?.text == "Ready to run: develop · develop" && card([phone])?.tone == .live)

        // A phone the server restarted under isn't live on it, on the widget as on the page: still said where it runs.
        var restarted = phone
        restarted.needsReload = true
        #expect(card([restarted])?.text == card([])?.text)
        let underRestart = PhonesPageModel(
            snapshot: Snapshot(phones: [restarted], servers: servers, checkedAt: now), connects: [:], dismissed: [],
            now: now, rules: .standard
        )
        #expect(underRestart.servers[0].tone == .problem)

        // Alone, the misplaced server's tooltip is its warning only: no empty ready line above it.
        let alone = PhonesCardModel(snapshot: Snapshot(servers: [servers[0]], checkedAt: now), connects: [:],
                                    dismissed: [], now: now, rules: .standard).servers
        #expect(alone?.help == PhonesCopy.Help.inNativeFolder("ios", port: 8081, of: "mobile"))
        #expect(alone?.text == "develop in mobile/ios")
    }

    /// Read from the server's folder in a round: an ios folder with no app, under one, is the app above's; an app's own
    /// folder is not.
    @Test func aServerInANativeFolderIsFoundByTheRound() async throws {
        func appAbove(_ folder: String, apps: [String: String]) async throws -> String? {
            let tools = Tools()
            tools.answer(listenLsof, "node 9465 alex 15u IPv6 0x1 0t0 TCP *:8081 (LISTEN)\n")
            let rig = try Rig(
                tools: tools, metro: FakeMetro([8081: "[]"]), processes: FakeProcesses(folders: [9465: folder], alive: []),
                readProject: { apps[$0] }
            )
            defer { rig.cleanUp() }
            await rig.module.refreshDevices()
            return rig.module.snapshot.servers.first?.appAbove
        }
        #expect(try await appAbove("/w/harbour-app/ios", apps: ["/w/harbour-app": "harbour-app"]) == "harbour-app")
        #expect(try await appAbove("/w/harbour-app/ios", apps: ["/w/harbour-app": "harbour-app", "/w/harbour-app/ios": "ios-app"]) == nil)
        #expect(try await appAbove("/w/harbour-app", apps: ["/w/harbour-app": "harbour-app"]) == nil)
    }

    // MARK: In reach only

    private func page(_ phones: [Phone]) -> PhonesPageModel {
        PhonesPageModel(snapshot: Snapshot(phones: phones, checkedAt: now), connects: [:], dismissed: [], now: now, rules: .standard)
    }

    private let inReach = [
        Phone(name: "Test iPhone", kind: .iPhone, id: "U1", link: .cable),
        Phone(name: "Pixel 8", kind: .android, id: "P1", link: .wifi),
    ]
    private let away = [
        Phone(name: "Spare iPad", kind: .iPad, id: "U2", link: .off),
        Phone(name: "Old iPhone", kind: .iPhone, id: "U3", link: .off),
    ]

    /// A device the Mac knows but can't reach is not listed, counted or named: asleep on the desk and in another
    /// building look the same, and neither can be acted on.
    @Test func onlyDevicesInReachAreListed() {
        let both = page([away[0], inReach[0], away[1], inReach[1]])
        #expect(both.connected.map(\.title) == ["Test iPhone", "Pixel 8"], "in the order the tools list them")
        #expect(both.connected.map(\.link) == ["cable", "Wi‑Fi"] && both.connected.allSatisfy { !$0.detail.isEmpty })
        #expect(both.emptyTitle == nil && both.phoneCount == "2 devices")
        // None in reach: the general next action, as with none known at all, never a name.
        let only = page(away)
        #expect(only.connected.isEmpty && only.phoneCount == nil)
        #expect(only.emptyTitle == page([]).emptyTitle && only.emptyMessage == page([]).emptyMessage)
        #expect(only.isFirstRun == page([]).isFirstRun)
    }

    /// A server says what builds for it: a build in the session it serves, or, from a session no server serves, one
    /// whose command named its port. Only while it runs.
    @Test func aServerSaysWhatIsBuildingForIt() {
        func build(_ platform: SessionFile.Build.Platform, _ status: SessionFile.Build.Status, port: Int? = nil) -> SessionFile.Build {
            SessionFile.Build(platform: platform, status: status, startedAt: ms(now) - 30_000,
                              endedAt: status == .running ? nil : ms(now) - 5_000, port: port)
        }
        func server(_ sessions: [SessionFile]) -> PhonesPageModel.Server {
            let servers = [AppServer(port: 8081, pid: 1, folder: "/w/a", branch: "develop", ownerSessionID: "s1")]
            return PhonesPageModel(snapshot: Snapshot(servers: servers, sessions: sessions, checkedAt: now), connects: [:],
                                   dismissed: [], now: now, rules: .standard).servers[0]
        }
        func session(_ id: String, _ cwd: String, _ builds: [SessionFile.Build]) -> SessionFile {
            SessionFile(sessionID: id, cwd: cwd, branch: "develop", isAppFolder: true, updatedAt: ms(now), builds: builds)
        }
        let both = server([session("s1", "/w/a", [build(.android, .running), build(.iOS, .running)])])
        #expect(both.builds.map(\.platform) == [.android, .iOS] && both.tone == .working)
        #expect(!both.detail.contains("Building"), "the builds have lines of their own in the row")
        let done = server([session("s1", "/w/a", [build(.iOS, .done)])])
        #expect(done.builds.isEmpty && done.tone == .off)
        // Elsewhere, with its port named: for this server; with another port: not.
        #expect(server([session("s9", "/w/elsewhere", [build(.android, .running, port: 8081)])]).tone == .working)
        #expect(server([session("s9", "/w/elsewhere", [build(.android, .running, port: 8082)])]).tone == .off)
    }

    @Test func aPhoneThatNeedsAReloadIsNotCountedLiveOnItsProjectsLine() {
        let stale = Phone(name: "Pixel 8", kind: .android, id: "P1", link: .cable, livePort: 8081, needsReload: true)
        let live = Phone(name: "Åsa's iPhone", kind: .iPhone, id: "U1", link: .cable, livePort: 8081)
        func server(_ phones: [Phone]) -> PhonesPageModel.Server {
            let servers = [AppServer(port: 8081, pid: 1, folder: "/w/b", branch: "develop")]
            return PhonesPageModel(snapshot: Snapshot(phones: phones, servers: servers, checkedAt: now), connects: [:],
                                   dismissed: [], now: now, rules: .standard).servers[0]
        }
        #expect(server([stale]).tone == .off && !server([stale]).detail.contains("Pixel 8"))
        #expect(server([stale, live]).tone == .live, "the dot says a phone is live; which one, its own row says")
    }

    // MARK: Without the plugin

    @Test func aReactNativeAppIsKnownByItsPackageJSON() {
        let app = Data(Fixtures.appPackageJSON.utf8)
        #expect(PhonesLogic.appProjectName(packageJSON: app, hasNativeFolder: true) == "harbour-app")
        // No ios or android folder beside it: a package, not an app.
        #expect(PhonesLogic.appProjectName(packageJSON: app, hasNativeFolder: false) == nil)
        // react-native only as a peer: a library.
        #expect(PhonesLogic.appProjectName(packageJSON: Data(Fixtures.libraryPackageJSON.utf8), hasNativeFolder: true) == nil)
        for bad in [#"{"name":"web","dependencies":{"react":"19"}}"#, #"{"dependencies":{"react-native":"0.80.0"}}"#,
                    #"{"name":"--","dependencies":{"react-native":"0.80.0"}}"#, "not json", "[]"] {
            #expect(PhonesLogic.appProjectName(packageJSON: Data(bad.utf8), hasNativeFolder: true) == nil, "\(bad)")
        }
    }

    @Test func theFolderIsReadForItsPackageJSONAndNativeFolders() throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        let folder = env.root.appending(path: "harbour-app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Fixtures.appPackageJSON.write(to: folder.appending(path: "package.json"), atomically: true, encoding: .utf8)
        #expect(PhonesModule.readProject(folder: folder.path) == nil)
        try FileManager.default.createDirectory(at: folder.appending(path: "android"), withIntermediateDirectories: true)
        #expect(PhonesModule.readProject(folder: folder.path) == "harbour-app")
        #expect(PhonesModule.readProject(folder: env.root.appending(path: "missing").path) == nil)
    }

    @Test func aServersAppIsReadFromItsFolder() async throws {
        let tools = Tools()
        tools.answer(listenLsof, "node 9465 alex 15u IPv6 0x1 0t0 TCP *:8081 (LISTEN)\n")
        let rig = try Rig(
            tools: tools, metro: FakeMetro([8081: "[]"]), processes: FakeProcesses(folders: [9465: "/w/harbour-app"], alive: []),
            readProject: { $0 == "/w/harbour-app" ? "harbour-app" : nil }
        )
        defer { rig.cleanUp() }
        await rig.module.refreshDevices()
        #expect(rig.module.snapshot.servers.map(\.projectName) == ["harbour-app"])
        #expect(rig.module.snapshot.servers.first?.ownerSessionID == nil)
    }

    @Test func aPhoneConnectsWithNoSessionFileByTheFoldersApp() async throws {
        let tools = Tools()
        tools.answer("adb -s RF8T1 shell pm list packages -3", Fixtures.adbPackageList)
        tools.answer("adb -s RF8T1 shell dumpsys package", Fixtures.dumpsysDebug)
        let rig = try Rig(tools: tools); defer { rig.cleanUp() }
        rig.module.snapshot = Snapshot(
            phones: [Phone(name: "SM S911B", kind: .android, id: "RF8T1", link: .cable)],
            servers: [AppServer(port: 8082, pid: 2, folder: "/w/harbour-app", branch: "main", projectName: "harbour-app")],
            checkedAt: rig.clock.now
        )
        await rig.module.connect(rig.module.snapshot.phones[0], to: 8082)
        #expect(tools.lines("adb -s RF8T1 shell monkey") == [
            "adb -s RF8T1 shell monkey -p com.example.harbourapp -c android.intent.category.LAUNCHER 1",
        ])
        #expect(rig.module.connects["RF8T1"]?.status == .connecting)

        // A folder with no app: which app to open isn't known, and nothing runs on the phone.
        rig.module.snapshot.servers[0].projectName = nil
        await rig.module.connect(rig.module.snapshot.phones[0], to: 8082)
        #expect(rig.module.connects["RF8T1"]?.error == PhonesCopy.unknownServer)
        #expect(tools.lines("adb -s RF8T1 shell monkey").count == 1)
    }
}
