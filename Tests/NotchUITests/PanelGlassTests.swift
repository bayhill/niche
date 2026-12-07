import AppKit
import Testing
@testable import NotchUI

@Suite("Panel glass")
@MainActor
struct PanelGlassTests {
    private typealias Answer = @convention(c) (AnyObject, Selector) -> Bool
    private static let selector = NSSelectorFromString("_hasActiveAppearance")

    private func activeAppearance(of window: NSWindow) -> Bool {
        unsafeBitCast(window.method(for: Self.selector), to: Answer.self)(window, Self.selector)
    }

    /// Unpinned, the glass changes colour when the panel takes the keyboard and back when it gives it up.
    @Test func drawsAsActiveWithoutBeingKey() {
        let panel = NotchPanel()
        #expect(!panel.isKeyWindow)
        #expect(activeAppearance(of: panel))
    }

    /// Only Niche's panel is pinned: any other window, Settings among them, dims as usual.
    @Test func leavesOtherWindowsAlone() {
        _ = NotchPanel()
        let other = NSPanel(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
        #expect(!activeAppearance(of: other))
    }
}
