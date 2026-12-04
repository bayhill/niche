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

    @Test func theEmptyCardSaysWhatToDoOrWhichPhoneIsOutOfReach() {
        func card(_ phones: [Phone]) -> PhonesCardModel {
            PhonesCardModel(snapshot: Snapshot(phones: phones, checkedAt: now), connects: [:], starts: [:], dismissed: [], now: now, rules: .standard)
        }
        let none = card([])
        #expect(none.emptyTitle != nil && none.emptyMessage != nil)
        let locked = card([Phone(name: "Test iPhone", kind: .iPhone, id: "U1", link: .off)])
        #expect(locked.emptyTitle == "Unlock or plug in Test iPhone" && locked.emptyMessage == nil)
        let two = card([Phone(name: "Test iPhone", kind: .iPhone, id: "U1", link: .off), Phone(name: "iPad", kind: .iPad, id: "U2", link: .off)])
        // Two out of reach: neither is named, and the title is not the one for no device.
        #expect(two.emptyTitle != nil && two.emptyTitle != none.emptyTitle && two.emptyTitle?.contains("Test iPhone") == false)
        #expect(card([Phone(name: "Pixel 8", kind: .android, id: "P1", link: .wifi)]).emptyTitle == nil)
        let page = PhonesPageModel(snapshot: .empty(at: now), connects: [:], starts: [:], dismissed: [], now: now, rules: .standard)
        #expect(page.emptyMessage == PhonesCopy.empty(missing: []).message)
        for text in [none.emptyTitle, none.emptyMessage, locked.emptyTitle, two.emptyTitle].compactMap(\.self) {
            #expect(!text.lowercased().contains("you") && !text.contains("!"))
        }
    }

    @Test func theEmptyListFollowsTheToolsTheMacLacks() {
        func page(_ missing: Set<PhoneTool>, phones: [Phone] = []) -> PhonesPageModel {
            PhonesPageModel(snapshot: Snapshot(phones: phones, missingTools: missing, checkedAt: now), connects: [:], starts: [:],
                            dismissed: [], now: now, rules: .standard)
        }
        // With neither tool nothing can be plugged in yet: installing one is the next action. With one, plugging in is.
        let plugIn = page([]).emptyTitle
        #expect(page([.xcode, .adb]).emptyTitle != plugIn)
        #expect(page([.xcode]).emptyTitle == plugIn && page([.adb]).emptyTitle == plugIn)
        // Each case says something of its own under the title.
        #expect(Set([page([]), page([.xcode]), page([.adb]), page([.xcode, .adb])].map(\.emptyMessage)).count == 4)
        // A phone listed: no empty state, whatever is missing.
        let listed = page([.adb], phones: [Phone(name: "Test iPhone", kind: .iPhone, id: "U1", link: .off)])
        #expect(listed.emptyTitle == nil && listed.emptyMessage == nil)
    }

    @Test func howItWorksOpensUnaskedOnlyWhileNothingIsListed() {
        func page(_ snapshot: Snapshot) -> PhonesPageModel {
            PhonesPageModel(snapshot: snapshot, connects: [:], starts: [:], dismissed: [], now: now, rules: .standard)
        }
        #expect(page(.empty(at: now)).isFirstRun)
        #expect(!page(Snapshot(phones: [Phone(name: "Pixel 8", kind: .android, id: "P1", link: .off)], checkedAt: now)).isFirstRun)
        #expect(!page(Snapshot(servers: [AppServer(port: 8081, pid: 1)], checkedAt: now)).isFirstRun)
        // A session with no server has Start one to show.
        #expect(!page(Snapshot(sessions: [session("s1", branch: "develop")], checkedAt: now)).isFirstRun)
    }

    @Test func whatAPhoneInReachOffersFollowsWhatThereIsToRun() {
        let one = AppServer(port: 8081, pid: 1, branch: "develop"), two = AppServer(port: 8082, pid: 2, branch: "main")
        func row(_ phone: Phone, _ servers: [AppServer]) -> PhonesCardModel.Row? {
            PhonesCardModel(snapshot: Snapshot(phones: [phone], servers: servers, checkedAt: now), connects: [:], starts: [:],
                            dismissed: [], now: now, rules: .standard).rows.first
        }
        let phone = Phone(name: "Pixel 8", kind: .android, id: "P1", link: .cable)
        // Nothing to run: no control. One project: a button for it. Two: one menu.
        let none = row(phone, [])
        #expect(none?.buttons.isEmpty == true && none?.choices.isEmpty == true && none?.menuTitle == nil)
        let single = row(phone, [one])
        #expect(single?.buttons.map(\.action) == [.show(phoneID: "P1", port: 8081)] && single?.choices.isEmpty == true)
        let both = row(phone, [one, two])
        #expect(both?.buttons.isEmpty == true && both?.menuTitle != nil)
        #expect(both?.choices.map(\.action) == [.show(phoneID: "P1", port: 8081), .show(phoneID: "P1", port: 8082)])
        #expect(none?.detail != single?.detail)
        // Live on one: the menu holds only the other, and Restart goes to the one it is on.
        var live = phone
        live.livePort = 8081
        let onOne = row(live, [one, two])
        #expect(onOne?.choices.map(\.action) == [.show(phoneID: "P1", port: 8082)] && onOne?.menuTitle != both?.menuTitle)
        #expect(onOne?.restart?.action == .show(phoneID: "P1", port: 8081))
        #expect(row(live, [one])?.menuTitle == nil)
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

    @Test func aLiveOrStalePhonesActionsGoInMoreOnACard() {
        let one = AppServer(port: 8081, pid: 1, branch: "develop"), two = AppServer(port: 8082, pid: 2, branch: "main")
        func row(_ phone: Phone, _ servers: [AppServer]) -> PhonesCardModel.Row? {
            PhonesCardModel(snapshot: Snapshot(phones: [phone], servers: servers, checkedAt: now), connects: [:], starts: [:],
                            dismissed: [], now: now, rules: .standard).rows.first
        }
        var live = Phone(name: "Pixel 8", kind: .android, id: "P1", link: .cable)
        live.livePort = 8081
        // Reload reaches every device on the project; Restart App, this phone; the others restart it with theirs.
        let more = row(live, [one, two])?.more
        #expect(more?.reload.action == .reload(port: 8081) && more?.restart.action == .show(phoneID: "P1", port: 8081))
        #expect(more?.others.map(\.action) == [.show(phoneID: "P1", port: 8082)])
        // With no other project, no section for one.
        #expect(row(live, [one])?.more?.others.isEmpty == true)
        // Switch To is in More on a card, and stays a menu of its own, under its header, on the page.
        #expect(row(live, [one, two])?.cardMenu == false && row(live, [one, two])?.menuHeader != nil)
        var stale = live
        stale.needsReload = true
        #expect(row(stale, [one, two])?.more?.restart.action == .show(phoneID: "P1", port: 8081))
        #expect(row(stale, [one, two])?.buttons.map(\.action) == [.reload(port: 8081)])
        // A phone on none keeps its Run menu on a card, with no header and nothing in More.
        let off = row(Phone(name: "Pixel 8", kind: .android, id: "P1", link: .cable), [one, two])
        #expect(off?.more == nil && off?.cardMenu == true && off?.menuHeader == nil)
        var waiting = live
        waiting.needsApproval = true
        #expect(row(waiting, [one, two])?.more == nil)
    }

    @Test func onlyAReloadTakesTheReloadSymbolOnThePage() {
        let reload = PhonesCardModel.Button(title: PhonesCopy.reload, action: .reload(port: 8081))
        #expect(reload.pageSymbol == PhonesCardModel.reloadSymbol)
        var sent = reload
        sent.symbol = "checkmark"
        #expect(sent.pageSymbol == "checkmark")
        #expect(PhonesCardModel.Button(title: "Run develop", action: .show(phoneID: "P1", port: 8081)).pageSymbol == nil)
    }

    @Test func aLoneRowGetsTheLinesItsBoxHasRoomFor() {
        #expect(HomeFit.column.phoneDetailLines(rows: 1) == 3 && HomeFit.column.phoneDetailLines(rows: 2) == 1)
        #expect(HomeFit.large.phoneDetailLines(rows: 1) == 2 && HomeFit.large.phoneDetailLines(rows: 3) == 1)
    }
}
