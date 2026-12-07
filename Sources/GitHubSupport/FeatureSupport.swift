import AppKit
import NotchCore
import SwiftUI

/// The general pasteboard, as the GitHub features' "Copy Command" uses it.
public enum GeneralPasteboard {
    /// Replaces the general pasteboard's contents with the text.
    public static func copy(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

public extension Duration {
    /// The duration in seconds, fractions included, for `Date` arithmetic.
    var timeInterval: TimeInterval {
        let c = components
        return TimeInterval(c.seconds) + TimeInterval(c.attoseconds) / 1e18
    }
}

/// "Updated 2m ago", kept fresh; "Checking" while a refresh runs.
public struct UpdatedText: View {
    let lastFetched: Date?
    let fetching: Bool

    public init(lastFetched: Date?, fetching: Bool) {
        self.lastFetched = lastFetched
        self.fetching = fetching
    }

    public var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            Text(text(at: context.date))
                .notchStyle(.caption)
                .lineLimit(1)
                .contentTransition(.numericText())
        }
    }

    private func text(at date: Date) -> String {
        if fetching || lastFetched == nil { return "Checking" }
        let age = Format.age(seconds: date.timeIntervalSince(lastFetched ?? date))
        return age == "now" ? "Updated just now" : "Updated \(age) ago"
    }
}
