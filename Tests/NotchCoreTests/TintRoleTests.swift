import NotchCore
import SwiftUI
import Testing

/// Each tint role draws its own token, so two roles never share a colour by accident.
@Suite struct TintRoleTests {
    @Test func everyRoleHasItsOwnColour() {
        let colours: [TintRole: Color] = [
            .primary: Tokens.Colors.textPrimary, .secondary: Tokens.Colors.textSecondary, .accent: Tokens.Colors.accent,
            .success: Tokens.Colors.success, .warning: Tokens.Colors.warning, .failed: Tokens.Colors.failed,
        ]
        #expect(Set(colours.keys) == Set(TintRole.allCases), "every role is pinned here")
        for role in TintRole.allCases { #expect(role.color == colours[role], "\(role)") }
        #expect(Set(TintRole.allCases.map { "\($0.color)" }).count == TintRole.allCases.count)
        #expect(!TintRole.allCases.contains { $0.color == Tokens.Colors.merged }, "merged's purple is no role's")
    }
}
