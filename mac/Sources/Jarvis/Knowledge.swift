import CryptoKit
import Foundation

/// Searches this profile's folders, notes and past calls. The optional company
/// endpoint gets the query and recognized names, never the local passages.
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

    struct Hit: Equatable, Sendable {
        var source: String
        var score: Int
        var text: String
    }

    struct Document {
        let label: String
        let name: String
        let text: String
    }

    /// A new snapshot for each request keeps spelling and results consistent, even if a file
    /// changes mid-search. Limit concurrent memory use by reading one query at a time.
    private static let reader = Reader()
    private actor Reader {
        func lookup(_ query: String, terms: [String], notes: [Document], key: SymmetricKey?) throws -> (text: String, names: [String]) {
            let snapshot = try Knowledge.readDocuments(in: Knowledge.folders)
            let documents = snapshot.documents + notes
            let alike = try Knowledge.soundAlikes(terms, in: documents)
            let words = terms.map { alike[$0]?.lowercased() ?? $0 }
            let files = try Knowledge.search(words, in: documents, limit: 8)
            try Task.checkCancellation()
            let logs = ImprovementLog.export(days: 30, key: key)
            let calls = try Knowledge.pastTalks(words, lines: logs)
            let best = (files + calls).sorted { $0.score > $1.score }.prefix(8)
            var sections = terms.compactMap { word in alike[word].map { "\"\(word)\" is probably \($0), misheard." } }
            if best.isEmpty {
                sections.append("Nothing about \"\(query)\" in the sources searched. Try fewer or different words.")
            } else {
                sections += best.map { "[\($0.source)]\n\($0.text)" }
            }
            if snapshot.incomplete {
                sections.append("Some files were unreadable or exceeded the local search limits. Results may be incomplete.")
            }
            return (sections.joined(separator: "\n\n"), alike.values.sorted())
        }
    }

    /// Cap the read itself in case a file grows after enumeration. Refuse a symlink even
    /// if it replaced a regular file between the directory walk and the open.
    private static func readFile(_ file: URL, _ limit: Int) throws -> Data {
        let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw CocoaError(.fileReadUnknown) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw CocoaError(.fileReadUnknown)
        }
        return try handle.read(upToCount: limit + 1) ?? Data()
    }

    /// Read only visible, regular text files. A configured folder may itself be a symlink,
    /// but a link inside it must not bring an unrelated file into a request.
    nonisolated static func readDocuments(
        in folders: [(label: String, url: URL)], maxFiles: Int = 600,
        maxFileBytes: Int = 2 * 1024 * 1024, byteBudget: Int = 32 * 1024 * 1024,
        read: (URL, Int) throws -> Data = readFile
    ) throws -> (documents: [Document], incomplete: Bool) {
        var documents: [Document] = []
        var visited = Set<URL>()
        var incomplete = false
        var remaining = byteBudget
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]
        for (label, root) in folders {
            try Task.checkCancellation()
            let base = root.resolvingSymlinksInPath()
            guard let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            var files: [URL] = []
            for case let file as URL in walker {
                try Task.checkCancellation()
                guard ["md", "txt"].contains(file.pathExtension.lowercased()),
                      let info = try? file.resourceValues(forKeys: keys),
                      info.isRegularFile == true, info.isSymbolicLink != true,
                      !visited.contains(file) else { continue }
                guard files.count < maxFiles else { incomplete = true; break }
                files.append(file)
                visited.insert(file)
            }
            for file in files.sorted(by: { $0.path < $1.path }) {
                try Task.checkCancellation()
                let allowance = min(remaining, maxFileBytes)
                guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                      size <= allowance, let data = try? read(file, allowance), data.count <= allowance,
                      let text = String(data: data, encoding: .utf8) else {
                    incomplete = true
                    continue
                }
                remaining -= data.count
                documents.append(Document(label: label, name: file.deletingPathExtension().lastPathComponent, text: text))
            }
        }
        try Task.checkCancellation()
        return (documents, incomplete)
    }

    /// Dictation can write "clause" for Klaus. Leave a correctly spelled name alone.
    nonisolated static func soundAlikes(_ words: [String], in documents: [Document]) throws -> [String: String] {
        let wanted = Dictionary(words.filter { $0.count >= 4 && $0.allSatisfy(\.isLetter) }.map { (sound($0), $0) }, uniquingKeysWith: { first, _ in first })
        guard !wanted.isEmpty else { return [:] }
        var counts: [String: [String: Int]] = [:]
        var sounds: [String: String] = [:]
        for document in documents {
            try Task.checkCancellation()
            var before: Character = "."
            for token in document.text.split(whereSeparator: { !$0.isLetter && !".!?\n#-*|:>".contains($0) }) {
                // Sentence starts are not evidence of a proper name.
                let candidate = before.isLetter && token.first?.isUppercase == true
                before = token.last ?? "."
                guard candidate else { continue }
                try Task.checkCancellation()
                let name = String(token.filter(\.isLetter))
                guard name.utf8.count <= 128, name.dropFirst().allSatisfy(\.isLowercase) else { continue }
                let code = sounds[name] ?? sound(name)
                if sounds.count < 2048 { sounds[name] = code }
                guard let word = wanted[code] else { continue }
                counts[word, default: [:]][name, default: 0] += 1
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
    @MainActor static func lookupAll(_ query: String) async throws -> String {
        try Task.checkCancellation()
        let asked = terms(query)
        guard !asked.isEmpty else { return "Say what to look up: a person, client, project, place or topic." }
        let notes = JarvisNotes.shared.notes.map { Document(label: "note", name: $0.title, text: $0.text) }
        let local = try await reader.lookup(query, terms: asked, notes: notes, key: ActivityMemory.key())
        try Task.checkCancellation()
        let remote = await company(([query] + local.names).joined(separator: " "))
        try Task.checkCancellation()
        guard let remote else { return local.text }
        return "[company memory]\n\(remote)\n\n\(local.text)"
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
            // "Dana." at the end of a question is Dana.
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".-@")) }.filter { $0.count >= 2 && !skip.contains($0) }
    }

    /// Where a word is in a text. One of up to three letters has to stand alone, give or take a
    /// plural: "Sam" is not in "the same", nor "AI" in "said". Longer ones also match inside a word.
    nonisolated static func range(of word: String, in text: String) -> Range<String.Index>? {
        guard word.count <= 3, word.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return text.range(of: word, options: .caseInsensitive) }
        func ends(_ index: String.Index) -> Bool { index == text.endIndex || !(text[index].isLetter || text[index].isNumber) }
        var from = text.startIndex
        while let found = text.range(of: word, options: .caseInsensitive, range: from..<text.endIndex) {
            let starts = found.lowerBound == text.startIndex || ends(text.index(before: found.lowerBound))
            let after = found.upperBound
            let plural = after < text.endIndex && (text[after] == "s" || text[after] == "S") && ends(text.index(after: after))
            if starts, ends(after) || plural { return found }
            from = after
        }
        return nil
    }

    /// Stable ties follow the configured folder order, then filename and paragraph.
    nonisolated static func search(_ words: [String], in documents: [Document], limit: Int) throws -> [Hit] {
        var hits: [Hit] = []
        for document in documents {
            try Task.checkCancellation()
            let bonus = score(document.name.lowercased(), words)
            let matches = passages(document.text, words: words, nameBonus: bonus)
            guard !matches.isEmpty else { continue }
            hits += matches.map { Hit(source: "\(document.label): \(document.name)", score: $0.score, text: $0.text) }
            hits = Array(hits.sorted { $0.score > $1.score }.prefix(limit))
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
            let all = found == 2 * words.count ? 10 : 0
            return (found + all + nameBonus, excerpt(trimmed, words: words))
        }
    }

    /// At most `limit` characters, starting a little before the first match when it sits further in:
    /// a long bullet list is one paragraph, and cutting it from the top can drop the very line that matched.
    nonisolated static func excerpt(_ text: String, words: [String], limit: Int = 900) -> String {
        guard text.count > limit,
              let match = words.compactMap({ range(of: $0, in: text)?.lowerBound }).min(),
              text.distance(from: text.startIndex, to: match) > limit / 2 else { return String(text.prefix(limit)) }
        let from = text.index(match, offsetBy: -limit / 3)
        // From the start of a line if there is one before the match.
        let start = text[from..<match].firstIndex(of: "\n").map { text.index(after: $0) } ?? from
        return String(text[start...].prefix(limit))
    }

    nonisolated static func score(_ hay: String, _ words: [String]) -> Int {
        words.reduce(0) { $0 + (range(of: $1, in: hay) == nil ? 0 : 2) }
    }

    /// What he asked and Jarvis answered on earlier calls (the improvement log, 30 days).
    nonisolated static func pastTalks(_ words: [String], lines: [String]) throws -> [Hit] {
        try lines.compactMap { line -> Hit? in
            try Task.checkCancellation()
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
