@testable import ClaudeAgentsModule
import Testing

/// The Alerts switch in Settings: where it stands, and when it can be moved.
@Suite struct AlertsSwitchTests {
    @Test func standsWhereClaudeCodeIsWhenNothingRuns() {
        let on = AlertsSwitch(state: .on, target: nil, changing: false, canChange: true)
        #expect(on.isOn && on.isEnabled)
        let off = AlertsSwitch(state: .off, target: nil, changing: false, canChange: true)
        #expect(!off.isOn && off.isEnabled, "also where a failed install leaves it, once the target is cleared")
        #expect(AlertsSwitch(state: .offStillRegistered, target: nil, changing: false, canChange: true).isOn == false,
                "off in Niche is off, whatever Claude Code still lists")
    }

    @Test func staysWhereTheUserMovedItWhileTheChangeRuns() {
        let turningOn = AlertsSwitch(state: .off, target: true, changing: true, canChange: true)
        #expect(turningOn.isOn && !turningOn.isEnabled)
        let turningOff = AlertsSwitch(state: .on, target: false, changing: true, canChange: true)
        #expect(!turningOff.isOn && !turningOff.isEnabled)
    }

    @Test func cannotMoveWithoutClaudeCodeOrBeforeTheModuleRuns() {
        #expect(!AlertsSwitch(state: .unavailable, target: nil, changing: false, canChange: true).isEnabled)
        #expect(!AlertsSwitch(state: .off, target: nil, changing: false, canChange: false).isEnabled)
    }
}
