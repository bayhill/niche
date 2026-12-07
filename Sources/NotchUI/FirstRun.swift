import NotchCore

/// What a fresh install gets: Home as the user chose it to start, and the welcome card in the notch.
@MainActor
public enum FirstRun {
    /// The welcome has been answered. Named for the Settings note it replaced, so nobody who dismissed that sees this.
    public static let onboarded = SettingsKey<Bool>("app.onboarded", default: false)

    /// Whether the welcome is still to come.
    public static func isNeeded(_ settings: SettingsStore) -> Bool { !settings.get(onboarded) }

    /// Stores the starting Home on a fresh install (`isNeeded`, nothing arranged yet). Never touches a stored
    /// arrangement, and leaves an older install that never arranged Home with the Home it has.
    ///
    /// - Parameter hasClaudeCode: whether Claude Code is set up on this Mac (`~/.claude` exists), read by the app.
    public static func prepareHome(_ settings: SettingsStore, hasClaudeCode: Bool) {
        guard isNeeded(settings), settings.get(NotchSettings.homeArrangement) == nil else { return }
        settings.set(NotchSettings.homeArrangement, StartingHome.arrangement(hasClaudeCode: hasClaudeCode))
    }
}

/// A fresh install's Home: three 1×2 widgets side by side, Calendar, Now Playing and Claude. Without Claude Code the
/// Claude widget would say nothing, so Convert takes its column; the one left out keeps its tab.
public enum StartingHome {
    public static func arrangement(hasClaudeCode: Bool) -> HomeArrangement {
        let (third, left): (ModuleID, ModuleID) = hasClaudeCode ? (.claudeAgents, .convert) : (.convert, .claudeAgents)
        return HomeArrangement(
            boxes: [
                (.calendar, HomeBox(column: 0, row: 0, size: .tall)),
                (.nowPlaying, HomeBox(column: 1, row: 0, size: .tall)),
                (third, HomeBox(column: 2, row: 0, size: .tall)),
            ],
            tabs: [left]
        )
    }
}
