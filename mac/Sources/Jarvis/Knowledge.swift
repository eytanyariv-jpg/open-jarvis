import Foundation

/// Everything Jarvis can know about the user, in one search: the brain (~/jarvis-home/brain, or
/// JARVIS_BRAIN), the memory notes (~/jarvis-home/memory, or JARVIS_MEMORY), the profile, meeting prep and transcripts, Jarvis's
/// own notes, and what was said on past calls. All local files, so a lookup takes milliseconds
/// and never needs the back office.
enum Knowledge {
    /// Markdown folders, in the order they are trusted when hits score the same.
    nonisolated static var folders: [(label: String, url: URL)] {
        var list: [(String, URL)] = [
            ("brain", brainFolder),
            ("memory", memoryFolder),
            ("profile", Settings.configFolder),
            ("meeting prep", MeetingPrep.folder),
        ]
        if let meetings = MeetingRecord.folder { list.append(("meeting", meetings)) }
        return list
    }

    nonisolated static var brainFolder: URL { folder("JARVIS_BRAIN", default: "brain") }
    nonisolated static var memoryFolder: URL { folder("JARVIS_MEMORY", default: "memory") }

    nonisolated static func folder(_ name: String, default path: String) -> URL {
        if let override = Settings.config(name), !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
        }
        let root = Settings.config("JARVIS_HOME") ?? "~/jarvis-home"
        return URL(fileURLWithPath: (root as NSString).expandingTildeInPath).appendingPathComponent(path)
    }

    /// BRAIN.md: the short version every agent loads. Small enough for the cached system prompt.
    nonisolated static var brain: String? {
        let file = brainFolder.appendingPathComponent("BRAIN.md")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(6000))
    }

    struct Hit: Equatable {
        var source: String
        var score: Int
        var text: String
    }

    /// The best passages for the query across every source, most relevant first.
    @MainActor static func lookup(_ query: String, limit: Int = 8) -> String {
        let asked = terms(query)
        guard !asked.isEmpty else { return "Say what to look up: a person, client, project, place or topic." }
        // Dictation writes "clause" for Klaus, so names that sound the same count too.
        let alike = soundAlikes(asked, in: folders.map(\.url))
        let words = asked.map { alike[$0]?.lowercased() ?? $0 }
        var hits = folders.flatMap { search(words, in: $0.url, label: $0.label) }
        hits += JarvisNotes.shared.search(query, limit: 5).map { Hit(source: "note: \($0.title)", score: 5, text: $0.text) }
        hits += pastTalks(words)
        let best = hits.sorted { $0.score > $1.score }.prefix(limit)
        guard !best.isEmpty else { return "Nothing about \"\(query)\" in his brain, memory, notes, meetings or past calls. Try fewer or other words, or ask_jarvis to check Notion and the repos." }
        let heard = asked.compactMap { word in alike[word].map { "\"\(word)\" is probably \($0), misheard." } }
        return (heard + best.map { "[\($0.source)]\n\($0.text)" }).joined(separator: "\n\n")
    }

    /// Names in his files that sound like a word he said but are spelled another way. A word that
    /// is itself a name there is left alone.
    nonisolated static func soundAlikes(_ words: [String], in folders: [URL], maxFiles: Int = 600) -> [String: String] {
        let wanted = Dictionary(words.filter { $0.count >= 4 && $0.allSatisfy(\.isLetter) }.map { (sound($0), $0) }, uniquingKeysWith: { first, _ in first })
        guard !wanted.isEmpty else { return [:] }
        var counts: [String: [String: Int]] = [:]
        for folder in folders {
            guard let walker = FileManager.default.enumerator(at: folder.resolvingSymlinksInPath(), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            var seen = 0
            for case let file as URL in walker where ["md", "txt"].contains(file.pathExtension.lowercased()) {
                seen += 1
                if seen > maxFiles { break }
                guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
                var before: Character = "."
                for token in text.split(whereSeparator: { !$0.isLetter && !".!?\n#-*|:>".contains($0) }) {
                    let name = token.filter(\.isLetter)
                    // A capital at the start of a sentence says nothing.
                    let starts = !before.isLetter || !(token.first?.isLetter ?? false)
                    before = token.last ?? "."
                    guard !starts, let first = name.first, first.isUppercase, name.dropFirst().allSatisfy(\.isLowercase), let word = wanted[sound(String(name))] else { continue }
                    counts[word, default: [:]][String(name), default: 0] += 1
                }
            }
        }
        return counts.compactMapValues { names in names.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key }
            .filter { word, name in name.lowercased() != word && counts[word]?.keys.contains { $0.lowercased() == word } != true }
    }

    /// How a word sounds, roughly: "clause", "Claus" and "Klaus" come out the same.
    nonisolated static func sound(_ word: String) -> String {
        var s = word.lowercased()
        for (a, b) in [("ck", "k"), ("ph", "f"), ("th", "t"), ("qu", "kw"), ("ch", "C"), ("ce", "se"), ("ci", "si"), ("cy", "sy"), ("c", "k"), ("z", "s"), ("y", "i"), ("ie", "i")] { s = s.replacingOccurrences(of: a, with: b) }
        var out = ""
        for letter in s where letter != out.last { out.append(letter) }
        return out.count > 3 && out.hasSuffix("e") ? String(out.dropLast()) : out
    }

    /// Local passages plus an optional company memory search: POST {"q", "k"} with Bearer JARVIS_RECALL_KEY
    /// to JARVIS_RECALL_URL, answering {"context": "..."}. Skipped when either is unset or it is slow.
    @MainActor static func lookupAll(_ query: String) async -> String {
        let local = lookup(query)
        // The company search gets the real name too, next to the word he was heard to say.
        let names = soundAlikes(terms(query), in: folders.map(\.url)).values.sorted()
        guard let company = await company(([query] + names).joined(separator: " ")) else { return local }
        return "[company memory]\n\(company)\n\n\(local)"
    }

    nonisolated static func company(_ query: String) async -> String? {
        guard let key = Settings.config("JARVIS_RECALL_KEY"), !query.isEmpty,
              let address = Settings.config("JARVIS_RECALL_URL"), let url = URL(string: address),
              url.scheme?.lowercased() == "https", url.host != nil, url.user == nil, url.password == nil
        else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 4)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["q": query, "k": 6])
        guard let reply = try? await URLSession.shared.data(for: request),
              (reply.1 as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: reply.0) as? [String: Any],
              let context = json["context"] as? String, !context.isEmpty
        else { return nil }
        return context
    }

    /// Lowercased words worth matching: short and common ones dropped.
    nonisolated static func terms(_ query: String) -> [String] {
        let skip: Set<String> = ["the", "and", "for", "with", "about", "what", "who", "how", "his", "her", "my", "me", "did", "does", "was", "are", "is", "a", "an", "of", "to", "in", "on"]
        return query.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "-" && $0 != "@" && $0 != "." }
            .map(String.init).filter { $0.count >= 2 && !skip.contains($0) }
    }

    /// Paragraphs of the folder's Markdown files, scored by how many query words they hold.
    nonisolated static func search(_ words: [String], in folder: URL, label: String, maxFiles: Int = 600) -> [Hit] {
        guard let walker = FileManager.default.enumerator(at: folder.resolvingSymlinksInPath(), includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return [] }
        var hits: [Hit] = []
        var seen = 0
        for case let file as URL in walker {
            guard ["md", "txt"].contains(file.pathExtension.lowercased()) else { continue }
            seen += 1
            if seen > maxFiles { break }
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            let name = file.deletingPathExtension().lastPathComponent
            hits += passages(text, words: words, nameBonus: score(name.lowercased(), words)).map {
                Hit(source: "\(label): \(name)", score: $0.score, text: $0.text)
            }
        }
        return hits
    }

    /// Scores each paragraph; a file whose name matches lifts all of its paragraphs a little.
    nonisolated static func passages(_ text: String, words: [String], nameBonus: Int = 0) -> [(score: Int, text: String)] {
        text.components(separatedBy: "\n\n").compactMap { paragraph in
            let trimmed = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let found = score(trimmed.lowercased(), words)
            guard found > 0 else { return nil }
            // Every word present beats many hits of one word.
            let all = words.allSatisfy { trimmed.lowercased().contains($0) } ? 10 : 0
            return (found + all + nameBonus, excerpt(trimmed, words: words))
        }
    }

    /// At most `limit` characters, starting a little before the first match when it sits further in:
    /// a long bullet list is one paragraph, and cutting it from the top can drop the very line that matched.
    nonisolated static func excerpt(_ text: String, words: [String], limit: Int = 900) -> String {
        guard text.count > limit,
              let match = words.compactMap({ text.range(of: $0, options: .caseInsensitive)?.lowerBound }).min(),
              text.distance(from: text.startIndex, to: match) > limit / 2 else { return String(text.prefix(limit)) }
        let from = text.index(match, offsetBy: -limit / 3)
        // From the start of a line if there is one before the match.
        let start = text[from..<match].firstIndex(of: "\n").map { text.index(after: $0) } ?? from
        return String(text[start...].prefix(limit))
    }

    nonisolated static func score(_ hay: String, _ words: [String]) -> Int {
        words.reduce(0) { $0 + (hay.contains($1) ? 2 : 0) }
    }

    /// What he asked and Jarvis answered on earlier calls (the improvement log, 30 days).
    @MainActor static func pastTalks(_ words: [String]) -> [Hit] {
        ImprovementLog.export(days: 30).compactMap { line -> Hit? in
            guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  ["request", "reply", "lesson"].contains(json["event"] as? String ?? ""),
                  let text = json["text"] as? String, !text.isEmpty else { return nil }
            let found = score(text.lowercased(), words)
            guard found > 0 else { return nil }
            let when = (json["at"] as? String).map { " \($0.prefix(10))" } ?? ""
            return Hit(source: "past call\(when), \(json["event"] as? String ?? "")", score: found - 1, text: String(text.prefix(400)))
        }
    }
}
