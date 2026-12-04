import Foundation

// A failed Connect in the card's words, and the tool's own line kept for whoever fixes it. Ports of register.tsx's
// `launchError`, `adbError` and `rawError`, reworded to Niche's copy rules (no "you" or "your").

extension PhonesLogic {
    /// `launchError`: what `devicectl device process launch` said, as something a person can act on.
    public nonisolated static func connectError(devicectl text: String) -> String {
        let i: NSRegularExpression.Options = .caseInsensitive
        if TextPattern.matches("locked", text, options: i) { return "The phone is locked. Unlock it, then try again." }
        if TextPattern.matches("not (be )?found|failed to find|unavailable|not connected", text, options: i) {
            return "The Mac can't reach the phone. Unlock it and check it's on the Mac's Wi‑Fi, then try again."
        }
        if TextPattern.matches("not installed|no application|unknown (bundle|application)", text, options: i) {
            return "The app isn't on the phone. Build it to the phone once, then try again."
        }
        if TextPattern.matches("timed? ?out", text, options: i) { return "The phone took too long to answer. Unlock it, then try again." }
        return connectFailed
    }

    /// `adbError`: what adb said when a Connect failed.
    public nonisolated static func connectError(adb text: String) -> String {
        let i: NSRegularExpression.Options = .caseInsensitive
        if TextPattern.matches("unauthorized", text, options: i) {
            return "The phone is asking whether to allow USB debugging. Allow it, then try again."
        }
        if TextPattern.matches("not found|offline|no devices", text, options: i) {
            return "The Mac can't reach the phone. Unlock it and check the cable, then try again."
        }
        return connectFailed
    }

    /// `rawError`: a tool's error line (else its first line), tidied, or nil when it printed nothing.
    public nonisolated static func rawError(_ text: String) -> String? {
        let lines = TextPattern.lines(text).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard let line = lines.first(where: { TextPattern.matches("error", $0, options: .caseInsensitive) }) ?? lines.first else {
            return nil
        }
        return tidy(line)
    }

    /// `tidy`: a compiler error without its folder, cut to 160 characters.
    nonisolated static func tidy(_ line: String) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"^.*/(?=[^/]+:[0-9]+:[0-9]+: error:)"#, with: "", options: .regularExpression)
        return trimmed.count > 160 ? "\(trimmed.prefix(157))…" : trimmed
    }
}
