import Foundation

/// How much Jarvis says, and the late-night "whisper" behavior: from 10 PM to 7 AM it talks
/// softer and shorter, and its chimes are half as loud.
enum Personality: String, CaseIterable, Sendable {
    case terse, normal, chatty

    var title: String {
        switch self {
        case .terse: return "Terse"
        case .normal: return "Normal"
        case .chatty: return "Chatty"
        }
    }

    /// A line for the system prompt. Normal adds nothing: the base prompt is already tuned for it.
    var rule: String? {
        switch self {
        case .terse: return "PERSONALITY: terse. Answer in as few words as possible, a fragment is fine. Never explain unless asked."
        case .normal: return nil
        case .chatty: return "PERSONALITY: chatty. Be warm and a bit more talkative: add one useful remark or follow-up idea when it helps, still in two or three sentences at most."
        }
    }

    static let quietStart = 22, quietEnd = 7

    static func isQuietHours(_ date: Date, calendar: Calendar = .current) -> Bool {
        let hour = calendar.component(.hour, from: date)
        return hour >= quietStart || hour < quietEnd
    }

    /// Everything about tone that changes with settings or the clock, for the system prompt.
    static func promptLines(_ personality: Personality = Settings.personality, at date: Date = Date(),
                            whisper: Bool = Settings.whisperAtNight, walk: Bool = Settings.walkMode,
                            glossary: String? = Settings.glossary, calendar: Calendar = .current) -> String? {
        var lines: [String] = []
        if let rule = personality.rule { lines.append(rule) }
        if walk {
            lines.append("WALK MODE: they are away from the screen (walking, driving). Say everything out loud in plain sentences; never rely on the board, cards or the screen, and don't do screen work unless they ask. Hand bigger jobs to the back office.")
        }
        if let glossary {
            lines.append("THEIR WORDS (what their shorthand and nicknames mean):\n" + glossary)
        }
        if whisper, isQuietHours(date, calendar: calendar) {
            lines.append("LATE NIGHT: it's late where they are. Keep every reply to one short, calm sentence.")
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// Jarvis's voice volume, softer in quiet hours.
    static func speakingVolume(_ base: Float, at date: Date = Date(), whisper: Bool = Settings.whisperAtNight) -> Float {
        whisper && isQuietHours(date) ? max(0.05, base * 0.6) : base
    }
}
