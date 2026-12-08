import AppKit
import Testing
@testable import NotchUI

/// Skipped on a macOS whose windows no longer answer `_hasActiveAppearance`: the pin then does nothing, and the glass
/// changes colour again (`NotchPanel.pinActiveAppearance`).
@Suite(
    "Panel glass",
    .enabled(if: NSWindow.instancesRespond(to: NSSelectorFromString("_hasActiveAppearance")), "this macOS has no _hasActiveAppearance")
)
@MainActor
struct PanelGlassTests {
    private typealias Answer = @convention(c) (AnyObject, Selector) -> Bool
    private static let selector = NSSelectorFromString("_hasActiveAppearance")

    /// Asks only a window that answers, so a missing selector fails the test rather than crashing the run.
    private func activeAppearance(of window: NSWindow) throws -> Bool {
        try #require(window.responds(to: Self.selector))
        return unsafeBitCast(window.method(for: Self.selector), to: Answer.self)(window, Self.selector)
    }

    /// Unpinned, the glass changes colour when the panel takes the keyboard and back when it gives it up.
    @Test func drawsAsActiveWithoutBeingKey() throws {
        let panel = NotchPanel()
        #expect(!panel.isKeyWindow)
        #expect(try activeAppearance(of: panel))
    }

    /// Only Niche's panel is pinned: any other window, Settings among them, dims as usual.
    @Test func leavesOtherWindowsAlone() throws {
        _ = NotchPanel()
        let other = NSPanel(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
        #expect(try !activeAppearance(of: other))
    }
}
