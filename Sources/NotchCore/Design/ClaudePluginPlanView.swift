import SwiftUI

/// The exact plan behind a switch or button that installs a plugin Niche ships into Claude Code: the steps, the
/// commands, the settings file before and after, and what removing it runs. Shown under "What this changes".
public struct ClaudePluginPlanView: View {
    let plan: InstallPlan
    /// What the removal is called, as in "Turning alerts off runs:".
    let removing: String

    public init(plan: InstallPlan, removing: String) {
        self.plan = plan; self.removing = removing
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.s) {
            ForEach(Array(plan.installSteps.enumerated()), id: \.offset) { i, step in
                Text("\(i + 1). \(step)").textSelection(.enabled)
            }
            ForEach(plan.installCommands, id: \.display) { command in
                Text(command.display).font(.callout.monospaced()).textSelection(.enabled)
            }
            JSONPreview(title: "~/.claude/settings.json before", json: plan.settingsBefore)
            JSONPreview(title: "After", json: plan.settingsAfter)
            Text("Only these two keys change, after a timestamped backup. Run /reload-plugins or restart open sessions to pick up the plugin.")
                .foregroundStyle(.secondary)
            Text("\(removing) runs:").foregroundStyle(.secondary)
            ForEach(plan.uninstallCommands, id: \.display) { command in
                Text(command.display).font(.callout.monospaced()).textSelection(.enabled)
            }
        }
    }
}

private struct JSONPreview: View {
    let title: String
    let json: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).foregroundStyle(.secondary)
            Text(json).font(.caption.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}
