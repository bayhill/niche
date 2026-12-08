import AppKit
@testable import NotchUI
import Testing

@Suite("Open menus")
@MainActor
struct OpenMenusTests {
    /// Kept alive, so no two share an identity.
    private let objects: [AnyObject] = [NSMenu(), NSMenu(), NSPopover()]
    private var menu: ObjectIdentifier { ObjectIdentifier(objects[0]) }
    private var other: ObjectIdentifier { ObjectIdentifier(objects[1]) }
    private var popover: ObjectIdentifier { ObjectIdentifier(objects[2]) }

    @Test func aMenuFromThePanelHoldsItUntilItEnds() {
        var menus = OpenMenus()
        let opened = menus.began(menu, fromPanel: true)
        let second = menus.began(popover, fromPanel: true)
        let oneClosed = menus.ended(menu)
        #expect(opened && !second && !oneClosed && menus.any)
        let closed = menus.ended(popover)
        #expect(closed && !menus.any)
    }

    /// The status item's menu or a picker in Settings: none of the panel's, so its begin and end change nothing.
    @Test func aMenuOpenedElsewhereIsNotCounted() {
        var menus = OpenMenus()
        let began = menus.began(other, fromPanel: false)
        #expect(!began && !menus.any)
        let ended = menus.ended(other)
        #expect(!ended)
    }

    /// An end with no begin, or a second end, cannot leave a later menu's begin unbalanced.
    @Test func anUnmatchedEndChangesNothing() {
        var menus = OpenMenus()
        let early = menus.ended(menu)
        let began = menus.began(menu, fromPanel: true)
        let ended = menus.ended(menu)
        let again = menus.ended(menu)
        #expect(!early && began && ended && !again)
        let next = menus.began(other, fromPanel: true)
        #expect(next && menus.any)
    }

    /// A begin whose end never comes is forgotten when the panel collapses, so the next menu counts again.
    @Test func resetForgetsAMenuWhoseEndNeverCame() {
        var menus = OpenMenus()
        _ = menus.began(menu, fromPanel: true)
        menus.reset()
        #expect(!menus.any)
        let next = menus.began(popover, fromPanel: true)
        #expect(next && menus.any)
    }
}
