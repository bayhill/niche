import Foundation
import NotchCore
import NotchCoreTesting
import Testing
@testable import PhonesModule

/// The card's model in the states that matter.
@Suite("Phones card")
@MainActor
struct PhonesCardTests {
    let now = Date(timeIntervalSince1970: 1_764_763_200)

    /// Three phones, two servers, a failed build in s1, a failed Connect and a release copy.
    private func failedState() -> (Snapshot, [String: ConnectRecord]) {
        let build = SessionFile.Build(
            platform: .iOS, phase: "Failed", status: .failed, startedAt: ms(now) - 151_000,
            endedAt: ms(now) - 20_000, error: "error: No profiles for 'harbourApp' were found: Xcode couldn't find any iOS App Development provisioning profiles",
            errorKind: .signing, port: 8082
        )
        let sessions = [
            SessionFile(sessionID: "s1", cwd: "/w/a", branch: "HB-1204-tidy-the-settings", isAppFolder: true, updatedAt: ms(now), build: build),
            SessionFile(sessionID: "s2", cwd: "/w/b", branch: "develop", isAppFolder: true, updatedAt: ms(now)),
            SessionFile(sessionID: "s3", cwd: "/w/c", branch: "feature/a-very-long-branch-name-that-goes-on", isAppFolder: true, updatedAt: ms(now)),
        ]
        let servers = [
            AppServer(port: 8081, pid: 1, folder: "/w/b", branch: "develop", ownerSessionID: "s2"),
            AppServer(port: 8082, pid: 2, folder: "/w/a", branch: "HB-1204-tidy-the-settings", ownerSessionID: "s1"),
        ]
        let phones = [
            Phone(name: "Test iPhone with a rather long name for its owner", kind: .iPhone, id: "U1", link: .cable, livePort: 8082),
            Phone(name: "Pixel 8", kind: .android, id: "P1", link: .wifi),
            Phone(name: "SM S911B", kind: .android, id: "R5", link: .cable),
        ]
        let connects = [
            "P1": ConnectRecord(phoneID: "P1", status: .failed, port: 8081, at: now.addingTimeInterval(-5),
                                error: "The Mac can't reach the phone. Unlock it and check the cable, then try again."),
            "R5": ConnectRecord(phoneID: "R5", status: .failed, port: 8082, at: now.addingTimeInterval(-5),
                                error: PhonesCopy.releaseCopy, isRelease: true),
        ]
        return (Snapshot(phones: phones, servers: servers, sessions: sessions, macName: "m.local", checkedAt: now), connects)
    }

    @Test func theSampleCard() {
        let module = PhonesModule.sample()
        let card = module.card
        #expect(card.build?.state != nil && card.build?.text.hasPrefix("iOS · Compiling · 0:4") == true)
        #expect(card.rows.map(\.title) == ["Test iPhone", "Pixel 8"])
        // Live: the line names its project, a menu holds the other ones, no buttons.
        #expect(card.rows[0].detail == "Live from HB-1204" && card.rows[0].buttons.isEmpty)
        #expect(card.rows[0].choices.map(\.title) == ["develop"])
        #expect(card.rows[1].detail == "Live from develop" && card.rows[1].choices.map(\.title) == ["HB-1204"])
        #expect(card.rows[0].restart?.action == .show(phoneID: card.rows[0].id, port: 8082))
        // The sample builds for HB-1204: that leads, with working's dot.
        #expect(card.servers?.text == "Building iOS for HB-1204 · Ready to run: develop")
        #expect(card.servers?.tone == .working)
    }

    /// The 1×2 column: what it lists.
    @Test func whatTheColumnLists() {
        let sample = PhonesModule.sample().card
        let (snapshot, connects) = failedState()
        let failed = PhonesCardModel(snapshot: snapshot, connects: connects, dismissed: [], now: now, rules: .standard)
        #expect(PhonesColumnContent.rows(sample).map(\.title) == ["Test iPhone", "Pixel 8"])
        #expect(!PhonesCardLayout.scrolls(sample, room: 2))
        // More than its two rows of cells hold: every one, scrolling, the failed build first so the end never hides it.
        #expect(PhonesColumnContent.rows(failed).map(\.id) == ["build", "U1", "P1", "R5"])
        #expect(PhonesCardLayout.scrolls(failed, room: 2))
    }

    /// While the rows fit, a failed build's row keeps the last place.
    @Test func aFailedBuildIsLastWhileTheRowsFit() {
        let (snapshot, connects) = failedState()
        let failed = PhonesCardModel(snapshot: snapshot, connects: connects, dismissed: [], now: now, rules: .standard)
        #expect(PhonesCardLayout.rows(failed, room: 4).map(\.id) == ["U1", "P1", "R5", "build"])
        #expect(!PhonesCardLayout.scrolls(failed, room: 4))
    }

    @Test func aFailedBuildFollowsEveryPhone() throws {
        let (snapshot, connects) = failedState()
        let card = PhonesCardModel(snapshot: snapshot, connects: connects, dismissed: [], now: now, rules: .standard)
        #expect(card.build?.state == .failed && card.build?.text == "iOS build failed after 2:11")
        // Every phone in reach, then the build: the card lists what does not fit, scrolling.
        #expect(card.rows.map(\.id) == ["U1", "P1", "R5", "build"])
        #expect(card.rows[1].buttons.map(\.title) == ["Try Again"])
        let build = try #require(card.rows.last)
        // The reason has a line of its own under the title and the buttons; the tool's own line is the help text.
        #expect(build.title == "iOS build for Test iPhone with a rather long name for its owner" && build.detail == PhonesCopy.naming(PhonesCopy.buildError(.signing), for: .iPhone) && build.isStacked)
        #expect(build.help?.hasPrefix("error: No profiles for 'harbourApp'") == true)
        #expect(build.buttons.map(\.title) == ["Ask Claude to Fix It"] && build.dismiss == .dismissBuild(sessionID: "s1", platform: .iOS))
        // No room for the servers line under three rows.
        #expect(card.servers == nil)
        // The longest reason, with the longest phone name.
        var long = snapshot
        long.sessions[0].build?.errorKind = .oldCopy
        let longCard = PhonesCardModel(snapshot: long, connects: connects, dismissed: [], now: now, rules: .standard)
        #expect(longCard.rows.last?.detail == PhonesCopy.naming(PhonesCopy.buildError(.oldCopy), for: .iPhone))

        // Dismissed: the phones get the room back, the release copy shows, and the servers line still waits.
        let dismissed = PhonesCardModel(
            snapshot: snapshot, connects: connects, dismissed: [snapshot.sessions[0].buildKey(try #require(snapshot.sessions[0].build))],
            now: now, rules: .standard
        )
        #expect(dismissed.build == nil)
        #expect(dismissed.rows.last?.buttons.map(\.title) == ["Put the Debug Build Back"])
    }

    @Test func onItsTabASessionWithNoServerOffersToAskClaudeToStartOne() throws {
        let sessions = [SessionFile(sessionID: "s1", cwd: "/w/a", branch: "HB-1205-x", isAppFolder: true, updatedAt: ms(now))]
        let snapshot = Snapshot(sessions: sessions, checkedAt: now)
        func page(asked: [String: Date]) -> PhonesPageModel {
            PhonesPageModel(snapshot: snapshot, connects: [:], asked: asked, dismissed: [], now: now, rules: .standard)
        }
        let line = try #require(page(asked: [:]).noServer.first)
        #expect(line.text == "No dev server for HB-1205" && line.button?.title == "Ask Claude to Start It")
        #expect(line.button?.action == .askStart(sessionID: "s1"))

        // For a minute after it was asked, the line says so, with no button to ask again.
        let asked = try #require(page(asked: ["s1": now.addingTimeInterval(-12)]).noServer.first)
        #expect(asked.text == "Asked Claude to start a dev server for HB-1205" && asked.button == nil)
        #expect(page(asked: ["s1": now.addingTimeInterval(-61)]).noServer.first?.button?.title == "Ask Claude to Start It")
    }

    /// Home leaves the line out at every size: the card has no line for it, and the page in a big box lists none.
    @Test func onHomeASessionWithNoServerShowsNoLine() {
        let unserved = SessionFile(sessionID: "s1", cwd: "/w/a", branch: "HB-1205-x", isAppFolder: true, updatedAt: ms(now))
        let alone = Snapshot(sessions: [unserved], checkedAt: now)
        #expect(PhonesCardModel(snapshot: alone, connects: [:], dismissed: [], now: now, rules: .standard).servers == nil)
        let home = PhonesPageModel(snapshot: alone, connects: [:], asked: [:], dismissed: [], now: now, rules: .standard, onHome: true)
        #expect(home.noServer.isEmpty)
        // Still not a first run: the servers column says there is none to run, as on the tab, not the guide.
        #expect(!home.isFirstRun && home.servers.isEmpty)

        // Beside a server elsewhere, the card names the server it has, where it used to name the session without one.
        let other = AppServer(port: 8081, pid: 1, folder: "/w/b", branch: "main")
        let both = Snapshot(servers: [other], sessions: [unserved], checkedAt: now)
        let card = PhonesCardModel(snapshot: both, connects: [:], dismissed: [], now: now, rules: .standard)
        #expect(card.servers?.text == "Ready to run: main" && card.servers?.button == nil)
        let homePage = PhonesPageModel(snapshot: both, connects: [:], asked: [:], dismissed: [], now: now, rules: .standard, onHome: true)
        #expect(homePage.noServer.isEmpty && homePage.servers.map(\.port) == [8081])
    }

    @Test func aSessionInTheFolderOfAServerIsServedByIt() {
        // s2 shares s1's folder, s3 works in a folder under it: the one server serves all three.
        let sessions = [
            SessionFile(sessionID: "s1", cwd: "/w/a", branch: "HB-1-x", isAppFolder: true, updatedAt: ms(now)),
            SessionFile(sessionID: "s2", cwd: "/w/a/", branch: "HB-2-x", isAppFolder: true, updatedAt: ms(now)),
            SessionFile(sessionID: "s3", cwd: "/w/a/packages/app", branch: "HB-3-x", isAppFolder: true, updatedAt: ms(now)),
        ]
        let server = AppServer(port: 8081, pid: 1, folder: "/w/a", branch: "HB-1-x", ownerSessionID: "s1")
        let card = PhonesCardModel(snapshot: Snapshot(servers: [server], sessions: sessions, checkedAt: now), connects: [:],
                                   dismissed: [], now: now, rules: .standard)
        #expect(card.servers?.button == nil && card.servers?.text == "Ready to run: HB-1")
        // A session beside it, not under it, is not.
        let beside = SessionFile(sessionID: "s4", cwd: "/w/ab", branch: "HB-4-x", isAppFolder: true, updatedAt: ms(now))
        let other = PhonesPageModel(snapshot: Snapshot(servers: [server], sessions: sessions + [beside], checkedAt: now),
                                    connects: [:], asked: [:], dismissed: [], now: now, rules: .standard)
        #expect(other.noServer.map(\.text) == ["No dev server for HB-4"])
        #expect(PhonesLogic.servingPort(for: sessions[2], servers: [server]) == 8081)
        #expect(PhonesLogic.servingPort(for: beside, servers: [server]) == nil)
    }

    /// "Live on" only for the app the build put there: one that arrived after the build began. The copy open before
    /// it, still listed until the next reading, is not it.
    @Test func liveOnlyOnceTheBuiltAppArrives() {
        let build = SessionFile.Build(platform: .iOS, target: "Test iPhone", status: .done, startedAt: ms(now) - 90_000,
                                      endedAt: ms(now) - 5_000, outcome: .opened)
        let session = SessionFile(sessionID: "s1", cwd: "/w/a", branch: "main", isAppFolder: true, updatedAt: ms(now), build: build)
        let servers = [AppServer(port: 8081, pid: 1, folder: "/w/a", branch: "main", ownerSessionID: "s1")]
        func line(arrived secondsAgo: Double) -> String? {
            var phone = Phone(name: "Test iPhone", kind: .iPhone, id: "U1", link: .cable, livePort: 8081)
            phone.liveSince = now.addingTimeInterval(-secondsAgo)
            return PhonesCardModel(snapshot: Snapshot(phones: [phone], servers: servers, sessions: [session], checkedAt: now),
                                   connects: [:], dismissed: [], now: now, rules: .standard).build?.text
        }
        #expect(line(arrived: 3) == "Live on Test iPhone · built in 1:25")
        #expect(line(arrived: 600)?.hasPrefix("Installed on Test iPhone in 1:25") == true)
    }

    /// Stale: what to do first, so a cut line keeps it; back from another branch, both branches.
    @Test func aStaleRowLeadsWithTheRestart() {
        let servers = [AppServer(port: 8081, pid: 1, folder: "/w/a", branch: "login-colours")]
        func detail(loaded: String?) -> String? {
            var phone = Phone(name: "Test iPhone", kind: .iPhone, id: "U1", link: .cable, livePort: 8081, needsReload: true)
            phone.loadedBranch = loaded
            return PhonesCardModel(snapshot: Snapshot(phones: [phone], servers: servers, sessions: [], checkedAt: now),
                                   connects: [:], dismissed: [], now: now, rules: .standard).rows.first?.detail
        }
        #expect(detail(loaded: "login-colours") == "Restart to see changes from login-colours")
        #expect(detail(loaded: nil) == "Restart to see changes from login-colours")
        #expect(detail(loaded: "main") == "Restart to run login-colours · still on main")
    }

    @Test func aPhoneLiveOnAnotherBranchThanItsLastBuildsIsMarkedSo() {
        let build = SessionFile.Build(platform: .iOS, target: "Test iPhone", status: .done, startedAt: ms(now) - 900_000,
                                      endedAt: ms(now) - 800_000)
        let sessions = [
            SessionFile(sessionID: "s1", cwd: "/w/a", branch: "HB-1-x", isAppFolder: true, updatedAt: ms(now), build: build),
            SessionFile(sessionID: "s2", cwd: "/w/b", branch: "develop", isAppFolder: true, updatedAt: ms(now)),
        ]
        let servers = [
            AppServer(port: 8081, pid: 1, folder: "/w/b", branch: "develop", ownerSessionID: "s2"),
            AppServer(port: 8082, pid: 2, folder: "/w/a", branch: "HB-1-x", ownerSessionID: "s1"),
        ]
        func row(livePort: Int?, sentTo: [String: SentRecord] = [:]) -> PhonesCardModel.Row? {
            let phone = Phone(name: "Test iPhone", kind: .iPhone, id: "U1", link: .cable, livePort: livePort)
            return PhonesCardModel(snapshot: Snapshot(phones: [phone], servers: servers, sessions: sessions, checkedAt: now),
                                   connects: [:], dismissed: [], now: now, rules: .standard, sentTo: sentTo).rows.first
        }
        // Built from s1, live on s2's server: the other branch.
        #expect(row(livePort: 8081)?.mark == .dot(.other, pulsing: false))
        #expect(row(livePort: 8081)?.detail == "Live from develop, not HB-1", "said in words, not by the dot alone")
        #expect(row(livePort: 8081)?.choices.map(\.title) == ["HB-1"])
        // On none: a Run menu for the two servers, and no button.
        #expect(row(livePort: nil)?.menuTitle == "Run" && row(livePort: nil)?.buttons.isEmpty == true)
        #expect(row(livePort: nil)?.choices.map(\.title) == ["develop", "HB-1"])
        // Named after the Claude Code window a server belongs to, whatever its branch is called.
        let named = PhonesCardModel(
            snapshot: Snapshot(phones: [Phone(name: "Test iPhone", kind: .iPhone, id: "U1", link: .cable, livePort: 8082)],
                               servers: servers, sessions: sessions, checkedAt: now),
            connects: [:], dismissed: [], now: now, rules: .standard, windowNames: ["s1": "Login colours", "s2": " "]
        ).rows.first
        #expect(named?.detail == "Live from Login colours")
        // A window with no name yet keeps the branch.
        #expect(named?.choices.map(\.title) == ["develop"])
        #expect(row(livePort: 8082)?.mark == .dot(.live, pulsing: false))
        #expect(row(livePort: nil)?.mark == .dot(.off, pulsing: false))
        // Shown on develop with the card's own button since: live there is live.
        let shown = ["U1": SentRecord(port: 8081, at: now.addingTimeInterval(-60))]
        #expect(row(livePort: 8081, sentTo: shown)?.mark == .dot(.live, pulsing: false))
        #expect(row(livePort: 8082, sentTo: shown)?.mark == .dot(.other, pulsing: false))
        // A Show before the build: the build is the later word.
        let before = ["U1": SentRecord(port: 8081, at: now.addingTimeInterval(-3_600))]
        #expect(row(livePort: 8081, sentTo: before)?.mark == .dot(.other, pulsing: false))
        // Sent to a server that has since stopped: the build's server stands.
        let stopped = ["U1": SentRecord(port: 8085, at: now)]
        #expect(row(livePort: 8081, sentTo: stopped)?.mark == .dot(.other, pulsing: false))
    }

    @Test func theCardsWordsKeepToTheCopyRules() {
        var texts = BuildErrorKind.allCases.map(PhonesCopy.buildError)
        texts += [PhonesCopy.cantReach("Test iPhone"), PhonesCopy.noMacName, PhonesCopy.noAdb,
                  PhonesCopy.unknownApp, PhonesCopy.unknownServer, PhonesCopy.serverStopped, PhonesCopy.releaseCopy, PhonesCopy.connected,
                  PhonesCopy.OutOfReach.title, PhonesCopy.noneConnected,
                  PhonesCopy.hide, PhonesCopy.disconnect, PhonesCopy.Hidden.title, PhonesCopy.Hidden.show,
                  PhonesCopy.Hidden.count(1), PhonesCopy.Hidden.count(2), PhonesCopy.Hidden.footer,
                  PhonesCopy.pluginNote, PhonesCopy.noServer, PhonesCopy.approval, PhonesCopy.notLive, PhonesCopy.nothingToRun]
        for missing in [[], [.xcode], [.adb], [.xcode, .adb]] as [Set<PhoneTool>] {
            texts += [PhonesCopy.empty(missing: missing).title, PhonesCopy.empty(missing: missing).message]
        }
        texts += [PhonesCopy.Guide.intro, PhonesCopy.Guide.close] + PhonesCopy.Guide.steps
        texts += [PhonesCopy.Help.run("develop", on: "Pixel 8"), PhonesCopy.Help.runMenu(on: "Pixel 8"),
                  PhonesCopy.Help.switchMenu(on: "Pixel 8"), PhonesCopy.Help.restart(on: "Pixel 8", code: "develop"),
                  PhonesCopy.Help.live("develop", phone: "Pixel 8", via: "cable"), PhonesCopy.Help.liveElsewhere("develop", phone: "Pixel 8", via: "cable"), PhonesCopy.Help.notLive(phone: "Pixel 8", via: "cable"),
                  PhonesCopy.Help.noServer, PhonesCopy.Help.approval, PhonesCopy.Help.releaseCopy,
                  PhonesCopy.Help.ready(["develop on 8081"]), PhonesCopy.Help.askStart("develop"),
                  PhonesCopy.stale("develop"), PhonesCopy.restart, PhonesCopy.switchTo, PhonesCopy.restartWith,
                  PhonesCopy.Help.stale("develop", phone: "Pixel 8", via: "cable")]
        texts += PhoneLink.allCases.map(PhonesCopy.link)
        texts += [PhonesCopy.noServer(for: "develop"), PhonesCopy.askedStart(for: "develop"), PhonesCopy.askStart]
        // A failed Connect's words, for every tool answer they know and one they don't.
        texts += [PhonesLogic.connectTimedOut, PhonesLogic.connectFailed]
        for line in ["locked", "not found", "not installed", "timed out", "something else", Fixtures.launchErrorOther] {
            texts.append(PhonesLogic.connectError(devicectl: line))
        }
        for line in ["unauthorized", "offline", "something else", Fixtures.adbErrorNotFound] {
            texts.append(PhonesLogic.connectError(adb: line))
        }
        // The cards in every state the module draws.
        let (snapshot, connects) = failedState()
        let s1 = snapshot.sessions[0].sessionID
        let lone = Snapshot(sessions: [snapshot.sessions[2]], checkedAt: now)
        var cards = [
            PhonesModule.sample().card,
            PhonesCardModel(snapshot: snapshot, connects: connects, dismissed: [], now: now, rules: .standard),
            PhonesCardModel(snapshot: snapshot, connects: connects, dismissed: [snapshot.sessions[0].build.map(snapshot.sessions[0].buildKey) ?? s1],
                            now: now, rules: .standard),
            PhonesCardModel(snapshot: lone, connects: [:], dismissed: [], now: now, rules: .standard),
        ]
        let phone = Phone(name: "Test iPhone", kind: .iPhone, id: "U9", link: .wifi)
        for record in [
            ConnectRecord(phoneID: "U9", status: .connecting, port: 8081, at: now, isLaunching: true),
            ConnectRecord(phoneID: "U9", status: .connecting, port: 8081, at: now.addingTimeInterval(-40)),
            ConnectRecord(phoneID: "U9", status: .failed, port: 8081, at: now),
        ] {
            let one = Snapshot(phones: [phone], servers: snapshot.servers, sessions: snapshot.sessions, checkedAt: now)
            cards.append(PhonesCardModel(snapshot: one, connects: ["U9": record], dismissed: [], now: now, rules: .standard))
        }
        for build in [
            SessionFile.Build(platform: .android, target: "Pixel 8", phase: "Installing", status: .running, startedAt: ms(now) - 30_000,
                              estimateMs: 20_000),
            SessionFile.Build(platform: .iOS, target: "Gone iPhone", status: .running, startedAt: ms(now) - 30_000, isLost: true),
            SessionFile.Build(platform: .iOS, target: "Test iPhone", status: .done, startedAt: ms(now) - 90_000, endedAt: ms(now) - 5_000),
            SessionFile.Build(platform: .iOS, target: "Gone iPhone", status: .failed, startedAt: ms(now) - 90_000, endedAt: ms(now) - 5_000),
        ] {
            var withBuild = snapshot
            withBuild.sessions[0].build = build
            cards.append(PhonesCardModel(snapshot: withBuild, connects: [:], dismissed: [], now: now, rules: .standard))
        }
        for card in cards {
            texts += card.rows.flatMap { [$0.title, $0.detail] + $0.buttons.map(\.title) }
            texts += [card.build?.text, card.servers?.text, card.servers?.button?.title, card.emptyTitle].compactMap { $0 }
        }
        #expect(texts.count > 80)
        for text in texts where !text.hasPrefix("error:") {
            let words = Set(text.lowercased().split { !$0.isLetter && $0 != "'" }.map(String.init))
            #expect(words.isDisjoint(with: ["you", "your", "you're", "we", "our", "we're"]), "\(text)")
            #expect(!text.contains("!"), "\(text)")
            #expect(!text.lowercased().contains("color"), "\(text)")
            // No file path on the card: it would only be cut (help text names it).
            #expect(!text.contains("/tmp/") && !text.contains(".log"), "\(text)")
        }
    }

    @Test func anIPadIsATablet() {
        #expect(PhonesCopy.naming("The phone is locked. Unlock it, then try again.", for: .iPad)
            == "The tablet is locked. Unlock it, then try again.")
        #expect(PhonesCopy.naming("Build it to the phone once.", for: .iPad) == "Build it to the tablet once.")
        #expect(PhonesCopy.naming("The phone is locked.", for: .iPhone) == "The phone is locked.")
        #expect(PhonesCopy.naming("The phone is locked.", for: .android) == "The phone is locked.")
        #expect(PhonesCopy.naming("The phone is locked.", for: nil) == "The phone is locked.")
    }
}
