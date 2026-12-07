import AppKit
import Testing
@testable import NotchUI

@Suite("Panel level")
@MainActor
struct PanelLevelTests {
    /// Above `.mainMenu + 1`, the open panel sits over a full-screen app's title-bar trigger on a notched display,
    /// and leaving the panel quickly leaves the title bar down (see `NotchPanel.level`).
    @Test func sitsBelowTheFullScreenTitleBarTrigger() {
        #expect(NotchPanel().level == .mainMenu + 1)
    }
}
