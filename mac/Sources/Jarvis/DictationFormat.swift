import Foundation

/// Turns raw speech into text ready to paste, like a dictation app: punctuation, capitals,
/// fillers and false starts gone, lists and paragraphs where he spoke them. His words stay his.
/// Haiku does it in about a second; past the timeout the local tidy-up is pasted instead.
enum DictationFormat {
    nonisolated static let model = "claude-haiku-5-5"
    nonisolated static let timeout: Double = 4

    nonisolated static let prompt = """
    You clean up dictated speech so it can be pasted straight into a text field. Reply with the cleaned text only: no quotes, no preamble, no notes.
    - Keep the speaker's words, meaning, voice and language. Never answer, summarize, shorten ideas, or add content.
    - Fix punctuation, capitals and obvious mis-hearings (Jarvis, Notion and \(Settings.vocabulary.joined(separator: ", ")) are names).
    - Remove fillers (um, uh, you know, like as filler), stutters and repeated words.
    - Apply self-corrections: "at 3, no wait, 4" becomes "at 4"; "scratch that" drops what came before it.
    - Spoken formatting: "new line", "new paragraph", "bullet", "comma", "period", "question mark" become the formatting, not words.
    - When they list three or more items, use a short list with "- " bullets; otherwise plain sentences. Split long text into paragraphs.
    - Match the app: chat apps (Messages, Slack, WhatsApp, Discord) get casual text with no sign-off and no trailing period on a single short line; email gets normal paragraphs; code editors and terminals get plain text without extra formatting.
    """

    /// Haiku's version, or the local tidy-up if it is slow, fails or returns something odd.
    nonisolated static func format(_ raw: String, app: String?, key: String?) async -> String {
        let local = tidy(raw)
        guard let key, Self.words(raw) >= 3 else { return local }
        let result = await withTaskGroup(of: String?.self) { group in
            group.addTask {
                let body: [String: Any] = [
                    "model": model,
                    "max_tokens": min(4000, 200 + raw.count),
                    "system": prompt,
                    "thinking": ["type": "disabled"],
                    "output_config": ["effort": "low"],
                    "messages": [["role": "user", "content": "App: \(app ?? "unknown")\nDictation:\n\(raw)"]],
                ]
                guard let reply = try? await ClaudeClient.post(body, key: key) else { return nil }
                let content = reply["content"] as? [[String: Any]] ?? []
                return content.compactMap { $0["text"] as? String }.joined()
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeout))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        return accept(result, raw: raw) ?? local
    }

    /// Rejects replies that answered instead of cleaning: far longer or far shorter than what he said.
    nonisolated static func accept(_ reply: String?, raw: String) -> String? {
        guard var text = reply?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        if text.count > 1, text.first == "\"", text.last == "\"" { text = String(text.dropFirst().dropLast()) }
        let (said, got) = (Double(words(raw)), Double(words(text)))
        guard got <= said * 1.3 + 4, got >= said * 0.35 else { return nil }
        return text
    }

    nonisolated static func words(_ text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace }).count
    }

    /// Without a model: drop fillers, collapse spaces, capitalize the start, end with a period.
    nonisolated static func tidy(_ raw: String) -> String {
        var text = " " + raw + " "
        for filler in ["um", "uh", "uhm", "umm", "erm", "er", "ah", "hmm", "mm"] {
            text = text.replacingOccurrences(of: "(?i)[ ,]+\(filler)[,.]?(?= )", with: "", options: .regularExpression)
        }
        // Letters only: "555 555 0100" is a phone number, not a stutter.
        text = text.replacingOccurrences(of: "\\b([\\p{L}']+)( \\1\\b)+", with: "$1", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        guard let first = text.first else { return "" }
        text = first.uppercased() + text.dropFirst()
        if let last = text.last, !".!?".contains(last) { text += "." }
        return text
    }
}
