import AppKit
import Foundation

/// The kill switch. "Stop everything" (or the panel button) stops what Jarvis is doing on this
/// Mac and turns away calls and texts from the Jarvis line until he says "resume everything".
/// Kept in UserDefaults so it survives a restart, and readable from any thread.
enum Pause {
    private static let key = "pausedAt"

    static var isOn: Bool { UserDefaults.standard.object(forKey: key) != nil }

    static var since: Date? { UserDefaults.standard.object(forKey: key) as? Date }

    static func set(_ on: Bool) {
        if on { UserDefaults.standard.set(Date(), forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        NotificationCenter.default.post(name: changed, object: nil)
    }

    static let changed = Notification.Name("JarvisPauseChanged")
}

/// "Run a self check": every key, permission and link Jarvis needs, green or red, with the fix.
enum SelfCheck {
    struct Item: Equatable {
        let name: String
        let ok: Bool
        let fix: String?
    }

    @MainActor static func run() -> [Item] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let t3 = ["/.local/bin/t3", "/.npm-global/bin/t3"].map { home.path + $0 } + ["/opt/homebrew/bin/t3", "/usr/local/bin/t3"]
        return [
            Item(name: "\(Settings.engine.name) key", ok: Settings.apiKey != nil, fix: "Add it in the panel under Settings"),
            Item(name: "Microphone", ok: Permissions.microphone, fix: "System Settings > Privacy & Security > Microphone"),
            Item(name: "Accessibility", ok: Permissions.accessibility, fix: "System Settings > Privacy & Security > Accessibility"),
            Item(name: "Screen Recording", ok: Permissions.screen, fix: "System Settings > Privacy & Security > Screen Recording"),
            Item(name: "Jarvis voice (ElevenLabs)", ok: Settings.elevenLabsKey != nil, fix: "Put ELEVENLABS_API_KEY in ~/.config/open-jarvis/jarvis.env"),
            Item(name: "Back office", ok: JarvisLink.isConnected, fix: "Set JARVIS_BACKOFFICE=claude in jarvis.env, or Panel > Back office > Connect a T3 thread"),
            Item(name: "t3 command", ok: t3.contains { FileManager.default.isExecutableFile(atPath: $0) }, fix: "Install the Jarvis server's t3 command"),
            Item(name: "Profile", ok: Settings.profile != nil, fix: "Write ~/.config/open-jarvis/profile.md"),
            Item(name: "Not paused", ok: !Pause.isOn, fix: "Say \"resume everything\""),
        ]
    }

    static func summary(_ items: [Item]) -> String {
        let bad = items.filter { !$0.ok }
        if bad.isEmpty { return "All \(items.count) checks passed." }
        return "\(items.count - bad.count) of \(items.count) checks passed. Needs fixing: " + bad.map { "\($0.name) (\($0.fix ?? "check it"))" }.joined(separator: "; ") + "."
    }
}

/// "/brief", "/note call Marcus" and friends in the text box: short ways to say common requests.
enum SlashCommand {
    static let all: [(name: String, help: String, expand: (String) -> String)] = [
        ("brief", "Morning brief", { _ in "Good morning. Give me my brief." }),
        ("recap", "How my day went", { _ in "How did my day go? Give me today's recap." }),
        ("note", "Write a note", { "Take a note: \($0)" }),
        ("todo", "Add a to-do", { "Add a to-do: \($0)" }),
        ("board", "Put it on the board", { $0.isEmpty ? "Show the board." : "Put this on the board: \($0)" }),
        ("cards", "Review flashcards", { _ in "Review my due flashcards." }),
        ("ask", "Hand to the back office", { "Ask the back office: \($0)" }),
        ("claude", "Start a coding agent", { "Have Claude do this: \($0)" }),
        ("check", "Self check", { _ in "Run a self check." }),
        ("ideas", "Brainstorm", { "Brainstorm ideas about \($0)" }),
        ("stop", "Stop everything", { _ in "Stop everything." }),
        ("resume", "Resume everything", { _ in "Resume everything." }),
    ]

    /// The request a slash command stands for, or the text unchanged.
    static func expand(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return text }
        let parts = trimmed.dropFirst().split(separator: " ", maxSplits: 1).map(String.init)
        guard let name = parts.first?.lowercased(), let command = all.first(where: { $0.name == name }) else { return text }
        return command.expand(parts.count > 1 ? parts[1] : "")
    }

    /// Commands whose name starts with what he has typed after the slash, for hints.
    static func matches(_ text: String) -> [(name: String, help: String)] {
        guard text.hasPrefix("/"), !text.contains(" ") else { return [] }
        let typed = text.dropFirst().lowercased()
        return all.filter { $0.name.hasPrefix(typed) }.map { ($0.name, $0.help) }
    }
}
