import Foundation

/// Haiku listens to the first words of each request: it picks the mode that fits (work for
/// doing and dictating, brainstorm for planning and thinking out loud, assist for the rest)
/// and writes a short spoken acknowledgement. Opus does the real work right after.
enum Router {
    nonisolated static let model = "claude-haiku-5-5"
    /// Opus is already working by then; past this the stock filler plays instead.
    nonisolated static let timeout: Double = 1.2

    struct Decision: Equatable, Sendable {
        var mode: Mode?
        var filler: String?
        /// False when the request has nothing to do with the screen, so no screenshot is sent.
        var screen = true
        /// He is studying or learning: Jarvis slows down and goes step by step.
        var study = false
    }

    nonisolated static let prompt = """
    You route a voice assistant's requests. Reply with JSON only: {"mode": "...", "filler": "...", "screen": true, "study": false}.
    mode:
    - "work": they want something done on their Mac or written: open, send, draft, reply, type, search, fill, click, dictation, quick commands.
    - "plan": they are thinking, planning, brainstorming or asking for advice or ideas: "what if", "how should I", "let's think", "help me plan".
    - "study": they are learning, revising, doing homework or math, or want something explained or to be quizzed: "explain", "teach me", "quiz me", "solve", "what's the derivative", "help me study".
    - "assist": anything else: questions, small talk, status checks.
    - "same": unclear, keep the current mode.
    screen: false only when the request clearly needs nothing on their screen (an idea, a question about the business, a plan, a quiz); true when unsure.
    study: true when they are studying, learning, revising or want something explained or quizzed.
    filler: 2 to 6 spoken words that show you got it, specific to the request, with dry British understatement, like "Right, Slack." or "Ooh, let's map it out." Never promise a result, no question, no emoji.
    """

    /// Asks Haiku; gives up after `timeout` so it never slows a request down much.
    nonisolated static func decide(_ words: String, current: Mode, key: String) async -> Decision {
        return await withTaskGroup(of: Decision?.self) { group in
            group.addTask {
                let body: [String: Any] = [
                    "model": model,
                    "max_tokens": 80,
                    "system": prompt,
                    "thinking": ["type": "disabled"],
                    "output_config": ["effort": "low"],
                    "messages": [["role": "user", "content": "Current mode: \(current.routeName)\nThey said: \(words)"]],
                ]
                guard let reply = try? await ClaudeClient.post(body, key: key) else { return nil }
                let content = reply["content"] as? [[String: Any]] ?? []
                return parse(content.compactMap { $0["text"] as? String }.joined())
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeout))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? Decision()
        }
    }

    nonisolated static func parse(_ text: String) -> Decision {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"),
              let json = try? JSONSerialization.jsonObject(with: Data(text[start...end].utf8)) as? [String: Any] else { return Decision() }
        let mode: Mode? = switch (json["mode"] as? String)?.lowercased() {
        case "work": .work
        case "plan", "brainstorm": .brainstorm
        case "study": .study
        case "assist": .assist
        default: nil
        }
        let filler = (json["filler"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let usable = filler.flatMap { $0.isEmpty || $0.count > 60 || $0.contains("?") ? nil : $0 }
        return Decision(mode: mode, filler: usable, screen: json["screen"] as? Bool ?? true, study: json["study"] as? Bool ?? false)
    }
}

extension Mode {
    var routeName: String {
        switch self {
        case .assist: return "assist"
        case .work: return "work"
        case .brainstorm: return "plan"
        case .study: return "study"
        }
    }
}
