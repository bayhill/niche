import Foundation
import NotchCore
import NotchCoreTesting
import Testing
@testable import PhonesModule

/// Which empty state applies, when the guide opens unasked, and what a device in reach offers.
@Suite("Phones: empty states and offers")
@MainActor
struct PhonesStateSheetTests {
    static let now = Date(timeIntervalSince1970: 1_764_763_200)
    var now: Date { Self.now }

    private func session(_ id: String, branch: String, build: SessionFile.Build? = nil) -> SessionFile {
        SessionFile(sessionID: id, cwd: "/w/\(id)", branch: branch, projectName: "harbour-app", isAppFolder: true,
                    updatedAt: ms(now), build: build)
    }

    @Test func theEmptyCardSaysWhatToDoAndNamesNoPhoneOutOfReach() {
        func card(_ phones: [Phone]) -> PhonesCardModel {
            PhonesCardModel(snapshot: Snapshot(phones: phones, checkedAt: now), connects: [:], dismissed: [], now: now, rules: .standard)
        }
        let none = card([])
        #expect(none.emptyTitle != nil && none.emptyMessage != nil)
        // Out of reach: asleep nearby and in another building look the same, so none is named.
        let locked = card([Phone(name: "Test iPhone", kind: .iPhone, id: "U1", link: .off)])
        #expect(locked.emptyTitle == none.emptyTitle && locked.emptyMessage == none.emptyMessage)
        let two = card([Phone(name: "Test iPhone", kind: .iPhone, id: "U1", link: .off), Phone(name: "iPad", kind: .iPad, id: "U2", link: .off)])
        #expect(two.emptyTitle == none.emptyTitle)
        #expect(card([Phone(name: "Pixel 8", kind: .android, id: "P1", link: .wifi)]).emptyTitle == nil)
        let page = PhonesPageModel(snapshot: .empty(at: now), connects: [:], dismissed: [], now: now, rules: .standard)
        #expect(page.emptyMessage == PhonesCopy.empty(missing: []).message)
        for text in [none.emptyTitle, none.emptyMessage, locked.emptyTitle, two.emptyTitle].compactMap(\.self) {
            #expect(!text.lowercased().contains("you") && !text.contains("!"))
        }
    }

    @Test func theEmptyListFollowsTheToolsTheMacLacks() {
        func page(_ missing: Set<PhoneTool>, phones: [Phone] = []) -> PhonesPageModel {
            PhonesPageModel(snapshot: Snapshot(phones: phones, missingTools: missing, checkedAt: now), connects: [:], 
                            dismissed: [], now: now, rules: .standard)
        }
        // With neither tool nothing can be plugged in yet: installing one is the next action. With one, plugging in is.
        let plugIn = page([]).emptyTitle
        #expect(page([.xcode, .adb]).emptyTitle != plugIn)
        #expect(page([.xcode]).emptyTitle == plugIn && page([.adb]).emptyTitle == plugIn)
        // Each case says something of its own under the title.
        #expect(Set([page([]), page([.xcode]), page([.adb]), page([.xcode, .adb])].map(\.emptyMessage)).count == 4)
        // A phone out of reach: the same state as none, whatever is missing.
        let away = page([.adb], phones: [Phone(name: "Test iPhone", kind: .iPhone, id: "U1", link: .off)])
        #expect(away.emptyTitle == page([.adb]).emptyTitle && away.emptyMessage == page([.adb]).emptyMessage)
        let connected = page([.adb], phones: [Phone(name: "Test iPhone", kind: .iPhone, id: "U1", link: .cable)])
        #expect(connected.emptyTitle == nil && connected.emptyMessage == nil)
    }

    @Test func howItWorksOpensUnaskedOnlyWhileNothingIsListed() {
        func page(_ snapshot: Snapshot) -> PhonesPageModel {
            PhonesPageModel(snapshot: snapshot, connects: [:], dismissed: [], now: now, rules: .standard)
        }
        #expect(page(.empty(at: now)).isFirstRun)
        // A device out of reach is not listed: nothing is, so the guide shows.
        #expect(page(Snapshot(phones: [Phone(name: "Pixel 8", kind: .android, id: "P1", link: .off)], checkedAt: now)).isFirstRun)
        #expect(!page(Snapshot(servers: [AppServer(port: 8081, pid: 1)], checkedAt: now)).isFirstRun)
        // A Claude Code session in an app folder: the columns say no dev server runs, rather than the guide.
        #expect(!page(Snapshot(sessions: [session("s1", branch: "develop")], checkedAt: now)).isFirstRun)
    }

    @Test func whatAPhoneInReachOffersFollowsWhatThereIsToRun() {
        let one = AppServer(port: 8081, pid: 1, branch: "develop"), two = AppServer(port: 8082, pid: 2, branch: "main")
        func row(_ phone: Phone, _ servers: [AppServer]) -> PhonesCardModel.Row? {
            PhonesCardModel(snapshot: Snapshot(phones: [phone], servers: servers, checkedAt: now), connects: [:], dismissed: [], now: now, rules: .standard).rows.first
        }
        let phone = Phone(name: "Pixel 8", kind: .android, id: "P1", link: .cable)
        // Nothing to run: no control. One project: a Run button for it. Two: one menu.
        let none = row(phone, [])
        #expect(none?.buttons.isEmpty == true && none?.choices.isEmpty == true && none?.menuTitle == nil)
        let single = row(phone, [one])
        #expect(single?.buttons.isEmpty == true && single?.menuTitle == PhonesCopy.run && single?.runsAtOnce == true)
        #expect(single?.choices.map(\.action) == [.show(phoneID: "P1", port: 8081)])
        #expect(single?.menuHelp == PhonesCopy.Help.run("develop", on: "Pixel 8"))
        let both = row(phone, [one, two])
        #expect(both?.buttons.isEmpty == true && both?.menuTitle != nil && both?.runsAtOnce == false)
        #expect(both?.choices.map(\.action) == [.show(phoneID: "P1", port: 8081), .show(phoneID: "P1", port: 8082)])
        // Both say Not live: what differs is whether there is something to run.
        #expect(none?.detail == PhonesCopy.notLive && single?.detail == PhonesCopy.notLive)
        // Live on one: Run too, the menu holding only the other under a header that says it restarts the app, and
        // Restart goes to the one it is on.
        var live = phone
        live.livePort = 8081
        let onOne = row(live, [one, two])
        #expect(onOne?.choices.map(\.action) == [.show(phoneID: "P1", port: 8082)] && onOne?.menuTitle == PhonesCopy.run)
        #expect(onOne?.menuHeader == PhonesCopy.restartWith && both?.menuHeader == nil)
        #expect(onOne?.restart?.action == .show(phoneID: "P1", port: 8081))
        #expect(row(live, [one])?.menuTitle == nil)
        // Out of date with one other project: still the Run menu, which names it, never one click beside Restart.
        var stale = live
        stale.needsReload = true
        let staleOnOne = row(stale, [one, two])
        #expect(staleOnOne?.menuTitle == PhonesCopy.run && staleOnOne?.choices.count == 1 && staleOnOne?.runsAtOnce == false)
        // Run is set where the row is made, not read from the title: only a phone not live offers it.
        #expect(single?.offersRun == true && both?.offersRun == true && staleOnOne?.offersRun == false && onOne?.offersRun == false)
        // Its menu on the button line, beside Restart; Run's at the end of the name's line.
        #expect(staleOnOne?.menuOnButtonLine == true && single?.menuOnButtonLine == false && both?.menuOnButtonLine == false)
        // Not allowed to debug yet: nothing can be sent to it, so nothing is offered, though it is in reach.
        var waiting = phone
        waiting.needsApproval = true
        let asked = row(waiting, [one, two])
        #expect(asked?.buttons.isEmpty == true && asked?.choices.isEmpty == true && asked?.restart == nil)
        #expect(asked?.mark == .dot(.problem, pulsing: false) && asked?.detail != both?.detail)
        // The connection to the Mac is the page's to show, apart from the state: none for a phone out of reach.
        var away = phone
        away.link = .off
        #expect(both?.link != nil && row(away, [one]) == nil)
    }

    @Test func aLiveOrStalePhoneHasOneRestartAppThatStandsOutWhileFlagged() {
        let one = AppServer(port: 8081, pid: 1, branch: "develop"), two = AppServer(port: 8082, pid: 2, branch: "main")
        func row(_ phone: Phone, _ servers: [AppServer] = [one, two]) -> PhonesCardModel.Row? {
            PhonesCardModel(snapshot: Snapshot(phones: [phone], servers: servers, checkedAt: now), connects: [:], dismissed: [], now: now, rules: .standard).rows.first
        }
        var live = Phone(name: "Pixel 8", kind: .android, id: "P1", link: .cable)
        live.livePort = 8081
        // Restart App on the project it is on, and no other button.
        #expect(row(live)?.restart?.action == .show(phoneID: "P1", port: 8081) && row(live)?.restart?.prominent == false)
        #expect(row(live)?.buttons.isEmpty == true)
        // Its Run menu keeps the other projects, under the header that says choosing one restarts the app.
        #expect(row(live)?.choices.map(\.action) == [.show(phoneID: "P1", port: 8082)] && row(live)?.menuHeader != nil)
        #expect(row(live, [one])?.choices.isEmpty == true)
        // Flagged: saved changes no longer reach it. Restart App stands out, alone.
        var stale = live
        stale.needsReload = true
        for flagged in [stale] {
            #expect(row(flagged)?.restart?.prominent == true && row(flagged)?.buttons.isEmpty == true)
            #expect(row(flagged)?.restart?.action == .show(phoneID: "P1", port: 8081))
        }
        // A phone on none runs a project rather than restarting: no Restart App, and no header over its Run menu.
        let off = row(Phone(name: "Pixel 8", kind: .android, id: "P1", link: .cable))
        #expect(off?.restart == nil && off?.menuHeader == nil && off?.choices.count == 2)
    }
}
