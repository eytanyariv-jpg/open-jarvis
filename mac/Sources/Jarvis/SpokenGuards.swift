import Foundation
import NaturalLanguage

/// Money and other private figures stay off the voice unless he asked for that very figure: there
/// may be people in the room.
/// This runs on every word that reaches the speaker, whatever the model wrote.
enum PrivateFigures {
    private static let scale = #"(\s?(k|m|bn?|thousand|million|billion|grand)\b)?"#
    private static let numberWord = #"(a|an|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety|hundred|thousand|million|billion|and|point|few|couple)"#
    private static let amount = #"((US|CA|A)?[$€£₪]\s?\d[\d,]*(\.\d+)?"# + scale
        + #"|\b\d[\d,]*(\.\d+)?"# + scale + #"\s?(dollars?|bucks|euros?|shekels?|cents|usd|grand)\b|\b"#
        + numberWord + #"([\s-]+(of )?"# + numberWord + #")*[\s-]+(dollars?|bucks|euros?|shekels?|cents|grand)\b)"#
    private static let period = #"(\s?(a|per|/|each|every)\s?(day|week|month|year|mo|yr|seat|user|hour)\b)?"#
    /// "MRR is 12k", "the account ending in 4417": private without a currency sign.
    private static let labelled = #"\b(balance|revenue|mrr|arr|income|profit|salary|net worth|cash)\b(\s(is|was|of|at|sits|stands|now|hit|reached|about|around|roughly|just|currently|on))*:?\s\d[\d,.]*(?!\d|\s?%|[\d,.]*\s?percent)"#
        + #"|\b\d[\d,.]*\s?(k|thousand|million)?\s(in |of )?(mrr|arr|revenue)\b"#
        + #"|\b(account|routing|card|social security|passcode|pin|(verification|one-time|login|security) code)\b[^.?!\d]{0,20}\d{3,}"#

    private static let topic = #"[$€£₪]|\b(how much|costs?|prices?|pricing|balances?|money|dollars?|bucks|revenue|mrr|arr|paid|pay|payments?|stripe|bank|accounts?|spend|spent|spending|budget|invoices?|charges?|charged|owes?|earn(ed)?|income|cash|worth|profit|sales|runway|salary|fees?|bill|bills|commission|rates?|refunds?|figures?|amounts?|codes?|card)\b"#
    private static let asking: Set<String> = ["check", "tell", "read", "show", "give", "calculate", "say", "pull", "get", "look", "find", "run", "add", "split", "convert", "list", "compare", "what", "how"]

    static func has(_ text: String) -> Bool { text.matches(amount) || text.matches(labelled) }

    /// A question or an order about money. "Biggest expense, but that's not even close" has the
    /// word in it, but asks for nothing.
    static func asksFor(_ words: String) -> Bool {
        guard words.matches(topic) else { return false }
        let lead = ClaudeClient.words(words).map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) }.drop { ClaudeClient.politeLead.contains($0) }
        return ClaudeClient.isQuestion(words) || lead.first.map(asking.contains) == true
    }

    /// Whether a figure may be said this turn. `words` are his own, or empty when the back office
    /// reports; `earlier` is the call so far.
    static func wasAsked(_ words: String, report: Bool, earlier: [Exchange]) -> Bool {
        if report {
            // The answer to a money question he handed off, until one with a figure in it has come back.
            var open = false
            for exchange in earlier {
                if exchange.heard.hasPrefix("BACK OFFICE") { if has(exchange.said) { open = false } } else if asksFor(exchange.heard), ClaudeClient.handoffs.contains(where: exchange.did.contains) { open = true }
            }
            return open
        }
        if asksFor(words) { return true }
        guard let last = earlier.last else { return false }
        let count = ClaudeClient.words(words).count
        // "Say it", "read it out" after a figure was put on screen, or "yes" to an offer of it.
        if has(last.said), count <= 6, words.matches(#"\b(say|read|tell me)\b"#) { return true }
        if last.said.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?"), last.said.matches(topic), !has(last.said), words.matches(#"^\W*(yes|yeah|yep|sure|please|go ahead|do it)\b"#) { return true }
        // "And last month?"
        return count <= 6 && ClaudeClient.isQuestion(words) && asksFor(last.heard)
    }

    /// The text without its figures, and whether any were taken out. Bad news keeps its sentence
    /// ("The payment failed"); one that is only about the figure goes.
    static func hidden(in text: String, sparing his: String) -> (text: String, hid: Bool) {
        let own = Set(his.ranges(of: #"\d[\d,]*(\.\d+)?"#).map { $0.replacingOccurrences(of: ",", with: "") })
        var hid = false
        let kept = ClaudeClient.sentences(text).map { sentence -> String in
            let figures = sentence.ranges(of: #"\d[\d,]*(\.\d+)?"#).map { $0.replacingOccurrences(of: ",", with: "") }
            // Saying his own number back to him gives nothing away.
            guard has(sentence), figures.isEmpty || !Set(figures).isSubset(of: own) else { return sentence }
            hid = true
            var rest = sentence.replacing(#"\s(of|for|at|worth)(\s(about|around|roughly|nearly|over|just))*\s"# + amount + period, with: "")
            rest = rest.replacing(#"\b(the|an?|his|her|your|my|our|their|this|that|\w+['\x{2019}]s)\s"# + amount + period + #"\s(?!(in|from|and|is|was|are|were|at|on|has|have|came|that|to|for|or|by|with|of|went|coming|incoming|left|total)\b)(?=[A-Za-z])"#, with: "$1 ")
            guard has(rest) else { return rest }
            let matters = rest.hasSuffixTrimmed("?") || rest.matches(#"\b(fail\w*|declin\w*|overdue|urgent|refund\w*|disput\w*|bounced|late|missed|cancel\w*|wrong|short)\b"#)
            guard matters, !rest.matches(labelled) else { return "" }
            return rest.replacing(amount + period, with: "an amount")
        }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        return (kept, hid)
    }
}

/// Talk in the room that isn't for Jarvis, and short words that were probably misheard.
enum Overheard {
    /// How long after the last exchange a remark may still belong to the conversation.
    static let warm: TimeInterval = 60

    /// Whether the words themselves show they are for Jarvis: its name, a question, an order, or
    /// something about himself. After a long gap, anything else gets no spoken answer.
    static func isForJarvis(_ words: String) -> Bool {
        if ClaudeClient.isQuestion(words) || words.matches(#"\b(jarvis|you|your|i|i'm|i'll|i've|i'd|me|my|we|let's|please|remind|thanks|back office)\b"#) { return true }
        // The word lists are English; in another language the model decides.
        let language = NLLanguageRecognizer()
        language.processString(words)
        if let (guess, sure) = language.languageHypotheses(withMaximum: 1).first, guess != .english, sure > 0.6 { return true }
        let lead = ClaudeClient.words(words).map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) }.drop { ClaudeClient.politeLead.contains($0) }
        return lead.first.map { ClaudeClient.commandVerbs.contains($0) || orders.contains($0) } == true
    }

    private static let orders: Set<String> = ["send", "text", "email", "call", "message", "tell", "ask", "check", "write", "draft", "type", "add", "make", "create", "set", "cancel", "delete", "put", "take", "click", "press", "select", "copy", "paste", "save", "book", "schedule", "move", "fix", "update", "look", "give", "explain", "calculate", "translate", "summarize", "log", "note", "clear", "scratch", "undo", "reply", "good", "goodnight", "hello", "hi", "prompt", "have", "get", "run", "wake", "cut", "try"]

    static func note(minutes: Int, working: Bool) -> String {
        "They last spoke with you \(minutes) minute\(minutes == 1 ? "" : "s") ago, and the microphone hears the whole room. Unless this is clearly a request or a question for you\(working ? ", or words to write into the field they are in" : ""), it's talk with someone else: reply with an empty message."
    }

    /// "I prove it" right after "nothing goes out until you approve PR 44" is most likely "I approve
    /// it". It's too unsure to act on and too important to ignore, so Jarvis asks. Nil when it's nothing like that.
    static func check(_ words: String, after earlier: [Exchange]) -> String? {
        let bare = words.lowercased().replacingOccurrences(of: "\u{2019}", with: "'").filter { $0.isLetter || $0.isWhitespace || $0 == "'" }.trimmingCharacters(in: .whitespaces)
        if bare.matches(#"^(yes |yeah |ok |okay )?(i |i'll |a |we |you )?(prove|proved|proof|proves|a prove|a proof|approval|a proven|proven) ?(it|that|this|them|of it|of that)?$"#) {
            // Reports and small talk may come in between.
            guard let asked = earlier.suffix(4).last(where: { $0.said.matches(#"\b(approv\w*|your (yes|ok|okay|go-ahead)|sign(ed)? off)\b"#) }) else { return nil }
            if let subject = asked.said.ranges(of: #"\bapprov(e|al of|ing)( of)? (the )?PR #?\d+"#).last, let number = subject.ranges(of: #"\d+"#).last { return "Approve PR \(number)?" }
            return "Approve it?"
        }
        // "Guess" for "yes", only straight after a question.
        if let last = earlier.last, last.said.hasSuffixTrimmed("?"), bare.matches(#"^(guess|yest|yas|yessir|chess|yet|yeast)$"#) { return "Was that a yes?" }
        return nil
    }
}

/// A job for Claude or the back office that never started, or failed, is always said.
enum FailedJob {
    static func line(for tool: String) -> String {
        switch tool {
        case "start_claude": return "Sorry, Claude didn't start that job."
        case "message_thread": return "Sorry, that message didn't reach Claude."
        default: return "Sorry, that back office job failed."
        }
    }

    /// Both halves: that something went wrong, and that it was this job.
    static func isMentioned(in reply: String, for tool: String = "ask_jarvis") -> Bool {
        if tool == "start_claude" {
            return ClaudeClient.sentences(reply).contains { $0.matches(#"\b(claude|codex|agent)\b"#) && $0.matches(#"n['\x{2019}]t\b|\bnot\b|\bfail\w*|\bunable\b|\bnever\b"#) }
        }
        return reply.matches(#"n['\x{2019}]t\b|\bnot\b|\bfail\w*|\bunable\b|\berrors?\b|\bno (t3 )?project\b|\bproblem\b|\bwrong\b|\bstuck\b|\bsigned out\b|\btimed out\b|\bnever\b"#)
            && reply.matches(#"\b(claude|codex|start\w*|threads?|projects?|back office|jobs?|agents?|send|sent|reach\w*|launch\w*|hand\w*|fail\w*|check\w*|finish\w*|get|pull\w*|find|found|read|load\w*|connect\w*|signed out|timed out|went)\b"#)
    }
}

private extension String {
    func matches(_ pattern: String) -> Bool { range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
    func replacing(_ pattern: String, with template: String) -> String { replacingOccurrences(of: pattern, with: template, options: [.regularExpression, .caseInsensitive]) }
    func hasSuffixTrimmed(_ suffix: String) -> Bool { trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix(suffix) }
    func ranges(of pattern: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }
        return regex.matches(in: self, range: NSRange(startIndex..., in: self)).compactMap { Range($0.range, in: self).map { String(self[$0]) } }
    }
}
