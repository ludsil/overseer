import Foundation

/// Formats the short-lived access tokens of the user's Claude accounts as plain text meant to be
/// pasted to another person or agent: a short header saying what the keys are and how to use
/// them, then one labeled block per account so each key is easy to tell apart.
///
/// Only the access token is ever included — never the rotating refresh token — so a copied key
/// can't renew itself or invalidate the sender's login; it simply stops working when it expires.
enum UsageKeys {
    struct Entry {
        let email: String
        let plan: String?
        let accessToken: String
        let expiresAt: Date?
    }

    static func format(_ entries: [Entry], now: Date = Date()) -> String {
        // Whoever receives these has usually just run out of Claude, so there is no assistant
        // left to work out how to apply them: each account is one line to paste into a terminal.
        var lines = [
            "# Claude usage keys (copied from Overseer, \(stamp(now, now: now, alwaysDate: true)))",
            "",
            "To switch to one of these accounts: quit Claude Code, then paste that account's line "
                + "into a terminal in your project folder. It reopens your last conversation there "
                + "on that account (remove --continue to start fresh).",
            "",
            "Each key is a short-lived Claude subscription token (used via CLAUDE_CODE_OAUTH_TOKEN). "
                + "It stops working at the expiry shown and can't be renewed, so ask for new keys "
                + "then instead of saving it anywhere.",
        ]
        for entry in entries {
            var label = [entry.email]
            if let plan = entry.plan, !plan.isEmpty { label.append(plan.capitalized) }
            if let expiresAt = entry.expiresAt {
                label.append("expires \(stamp(expiresAt, now: now)) (in \(remaining(expiresAt, now: now)))")
            }
            lines += ["", "## " + label.joined(separator: " · "), launchCommand(entry.accessToken)]
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// A paste-and-go line. An API key or token already in the recipient's shell would outrank
    /// the shared one, so those are unset for this run only.
    static func launchCommand(_ token: String) -> String {
        "env -u ANTHROPIC_API_KEY -u ANTHROPIC_AUTH_TOKEN CLAUDE_CODE_OAUTH_TOKEN=\(token) claude --continue"
    }

    /// The soonest expiry among the entries, for the confirmation message.
    static func earliestExpiry(_ entries: [Entry]) -> Date? {
        entries.compactMap(\.expiresAt).min()
    }

    /// "18:52" for today, "Mon 7 Dec 09:10" otherwise — enough to read at a glance.
    static func stamp(_ date: Date, now: Date, alwaysDate: Bool = false) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        let today = !alwaysDate && Calendar.current.isDate(date, inSameDayAs: now)
        formatter.dateFormat = today ? "HH:mm" : "EEE d MMM HH:mm"
        return formatter.string(from: date)
    }

    private static func remaining(_ date: Date, now: Date) -> String {
        let minutes = max(0, Int(date.timeIntervalSince(now) / 60))
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }
}
