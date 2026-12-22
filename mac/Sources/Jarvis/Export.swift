import AppKit

/// "Export everything": notes, to-dos, flashcards and pinned favorites as plain files in a dated
/// folder on the Desktop, readable without Jarvis. The originals stay sealed where they are.
enum ExportAll {
    struct Bundle: Equatable {
        var notes: String
        var todos: String
        var cards: String
        var favorites: String
    }

    static func csv(_ field: String) -> String {
        "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    static func build(notes: [(title: String, text: String)], todos: [(title: String, done: Bool)],
                      cards: [(deck: String, front: String, back: String)], favorites: [String]) -> Bundle {
        Bundle(
            notes: notes.map { "## \($0.title)\n\n\($0.text)\n" }.joined(separator: "\n"),
            todos: todos.map { "- [\($0.done ? "x" : " ")] \($0.title)" }.joined(separator: "\n") + "\n",
            cards: "deck,front,back\n" + cards.map { [csv($0.deck), csv($0.front), csv($0.back)].joined(separator: ",") }.joined(separator: "\n") + "\n",
            favorites: favorites.joined(separator: "\n") + "\n")
    }

    /// Writes the files and returns the folder.
    @MainActor static func run(now: Date = Date()) throws -> URL {
        if let warning = JarvisNotes.shared.warning ?? JarvisTasks.shared.warning ?? StudyDecks.shared.warning {
            throw ActionError(warning)
        }
        let bundle = build(notes: JarvisNotes.shared.notes.map { ($0.title, $0.text) },
                           todos: JarvisTasks.shared.items.filter { $0.kind == .todo }.map { ($0.title, $0.state == .done) },
                           cards: StudyDecks.shared.cards.map { ($0.deck, $0.front, $0.back) },
                           favorites: Daily.shared.favorites)
        let desktop = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
        let folder = desktop.appendingPathComponent("Jarvis export \(Savings.dayKey(now))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, text) in [("notes.md", bundle.notes), ("todos.md", bundle.todos), ("flashcards.csv", bundle.cards), ("favorites.txt", bundle.favorites)] {
            try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        NSWorkspace.shared.activateFileViewerSelecting([folder])
        return folder
    }
}

/// "What can you do?": a card of things to try, and a short spoken tour.
enum Tour {
    static let tryThese: [String] = [
        "\"Set a timer for 10 minutes\"",
        "\"Start a 25 minute focus on the proposal\"",
        "\"Brainstorm ideas for the ad funnel\"",
        "\"Put the sales process on the board\"",
        "\"Have Claude fix the login bug in my-app\"",
        "\"Suit up\" for the war room HUD",
        "\"Stop everything\" if anything goes wrong",
        "Type / in the text box for shortcuts",
        "Select text anywhere, right-click, Services > Ask Jarvis",
    ]

    @MainActor static func show() -> String {
        Board.shared.add(BoardItem(title: "Things to try", content: .card(kind: "idea", body: "Say or type any of these.", bullets: tryThese, stat: nil)))
        return "A card with things to try is on the board. Give them a 20-second spoken tour of the three most useful, then stop."
    }
}
