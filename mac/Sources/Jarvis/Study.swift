import AppKit
import CryptoKit
import Foundation

/// Flashcard decks that last: every card Jarvis shows is kept, sealed, on this Mac, with a
/// Leitner box. Missed cards come back in ten minutes; known ones wait longer each time.
@MainActor
final class StudyDecks: ObservableObject {
    struct Card: Codable, Equatable {
        var deck: String
        var front: String
        var back: String
        var box = 0
        var due = Date()
        var seen = 0
        var missed = 0
        var lastReviewed: Date?
    }

    static let shared = StudyDecks()
    @Published private var storage: StoredRows<Card>
    var cards: [Card] { storage.values }
    var warning: String? { storage.warning }

    /// Days to wait after a right answer, by box.
    nonisolated static let intervals: [Double] = [0, 1, 3, 7, 14, 30]
    nonisolated static let againAfter: TimeInterval = 10 * 60

    init(file: URL? = Vault.folder?.appendingPathComponent("decks.sealed"), key: SymmetricKey? = ActivityMemory.key()) {
        storage = StoredRows("flashcards", at: file, key: key)
    }

    @discardableResult
    func keep(deck: String, _ new: [BoardItem.Flashcard]) -> Bool {
        var changed = cards
        for card in new where !changed.contains(where: { Self.same($0, deck: card.deck ?? deck, front: card.front) }) {
            changed.append(Card(deck: card.deck ?? deck, front: card.front, back: card.back))
        }
        return storage.replace(with: changed)
    }

    @discardableResult
    func record(deck: String, front: String, knew: Bool, at now: Date = Date()) -> Bool {
        guard let index = cards.firstIndex(where: { Self.same($0, deck: deck, front: front) }) else { return false }
        var changed = cards
        changed[index] = Self.next(cards[index], knew: knew, at: now)
        return storage.replace(with: changed)
    }

    /// Where a card goes after an answer. Pure, so it can be tested.
    nonisolated static func next(_ card: Card, knew: Bool, at now: Date) -> Card {
        var card = card
        card.seen += 1
        card.lastReviewed = now
        if knew {
            card.box = min(card.box + 1, intervals.count - 1)
            card.due = now.addingTimeInterval(intervals[card.box] * 86400)
        } else {
            card.missed += 1
            card.box = 0
            card.due = now.addingTimeInterval(againAfter)
        }
        return card
    }

    /// Cards due now, the most-missed first. An empty deck name means every deck.
    func due(deck: String = "", at now: Date = Date(), limit: Int = 30) -> [Card] {
        let wanted = deck.trimmingCharacters(in: .whitespaces)
        return Array(cards.filter { $0.due <= now && (wanted.isEmpty || $0.deck.localizedCaseInsensitiveContains(wanted)) }
            .sorted { ($0.missed, $1.due) > ($1.missed, $0.due) }
            .prefix(limit))
    }

    var deckNames: [String] { Array(Set(cards.map(\.deck))).sorted() }

    func reviewed(since: Date) -> (cards: Int, missed: Int) {
        let today = cards.filter { ($0.lastReviewed ?? .distantPast) >= since }
        return (today.count, today.filter { $0.box == 0 }.count)
    }

    func forget(deck: String) {
        storage.replace(with: cards.filter { $0.deck.caseInsensitiveCompare(deck) != .orderedSame })
    }

    nonisolated private static func same(_ card: Card, deck: String, front: String) -> Bool {
        card.deck.caseInsensitiveCompare(deck) == .orderedSame && card.front == front
    }
}

/// One sitting with a deck: every card once, then only the missed ones until they stick. A known
/// card must not come back in the same sitting, or it would be put off for days it hasn't earned.
struct StudyRound: Equatable {
    let count: Int
    private var queue: [Int]
    private(set) var known = 0

    init(count: Int) {
        self.count = count
        queue = Array(0..<max(count, 0))
    }

    /// The card to show, or nil once every card is known.
    var current: Int? { queue.first }

    mutating func answer(knewIt: Bool) {
        guard !queue.isEmpty else { return }
        let card = queue.removeFirst()
        if knewIt { known += 1 } else { queue.append(card) }
    }
}

/// The end-of-day card: where the time went, what got done, what's open, what was learned.
enum Recap {
    struct Inputs {
        var spans: [ActivityMemory.Span] = []
        var todosOpen: [String] = []
        var todosDone: [String] = []
        var notes: [String] = []
        var reviewed = 0
        var missed = 0
        var due = 0
    }

    /// Minutes per app, biggest first.
    static func topApps(_ spans: [ActivityMemory.Span], limit: Int = 4) -> [(app: String, minutes: Int)] {
        let totals = Dictionary(grouping: spans, by: \.app).mapValues { $0.reduce(0) { $0 + $1.minutes } }
        return totals.sorted { $0.value > $1.value }.prefix(limit).map { ($0.key, Int($0.value.rounded())) }.filter { $0.minutes > 0 }
    }

    static func hours(_ minutes: Int) -> String {
        minutes < 60 ? "\(minutes)m" : minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m"
    }

    static func build(_ inputs: Inputs) -> (stat: String?, bullets: [String]) {
        let total = Int(inputs.spans.reduce(0) { $0 + $1.minutes }.rounded())
        var bullets: [String] = []
        let top = topApps(inputs.spans)
        if !top.isEmpty { bullets.append("Time: " + top.map { "\($0.app) \(hours($0.minutes))" }.joined(separator: ", ")) }
        if !inputs.todosDone.isEmpty { bullets.append("Done: " + inputs.todosDone.prefix(3).joined(separator: "; ")) }
        if !inputs.todosOpen.isEmpty {
            bullets.append("Still open (\(inputs.todosOpen.count)): " + inputs.todosOpen.prefix(3).joined(separator: "; "))
        }
        if !inputs.notes.isEmpty { bullets.append("Notes: " + inputs.notes.prefix(3).joined(separator: ", ")) }
        if inputs.reviewed > 0 { bullets.append("Studied \(inputs.reviewed) cards, \(inputs.missed) to redo") }
        if inputs.due > 0 { bullets.append("\(inputs.due) flashcards due for review") }
        return (total > 0 ? "\(hours(total)) on the Mac" : nil, Array(bullets.prefix(8)))
    }

    /// To-dos checked off since then, whenever they were added.
    static func finished(_ tasks: [JarvisTasks.Item], since: Date) -> [String] {
        tasks.filter { $0.state == .done && ($0.finished ?? $0.date) >= since }.map(\.title)
    }

    @MainActor
    static func today(now: Date = Date()) -> Inputs {
        let midnight = Calendar.current.startOfDay(for: now)
        let tasks = JarvisTasks.shared.items.filter { $0.kind == .todo }
        let studied = StudyDecks.shared.reviewed(since: midnight)
        return Inputs(spans: ActivityMemory.shared.today(since: midnight),
                      todosOpen: tasks.filter { $0.state == .waiting || $0.state == .working }.map(\.title),
                      todosDone: Self.finished(tasks, since: midnight),
                      notes: JarvisNotes.shared.notes.filter { $0.date >= midnight }.map(\.title),
                      reviewed: studied.cards, missed: studied.missed,
                      due: StudyDecks.shared.due(at: now, limit: 999).count)
    }

    /// Puts today's recap on the board and returns it in words for the model.
    @MainActor
    @discardableResult
    static func show(now: Date = Date()) -> String {
        let (stat, bullets) = build(today(now: now))
        guard stat != nil || !bullets.isEmpty else { return "Nothing to recap yet today." }
        Board.shared.add(BoardItem(title: "Today", content: .card(kind: "recap", body: nil, bullets: bullets, stat: stat)))
        return ([stat].compactMap { $0 } + bullets).joined(separator: "\n")
    }
}

/// Fires the recap once a day at 6 PM, while Jarvis runs.
@MainActor
final class DailyRecapTimer {
    static let shared = DailyRecapTimer()
    private var timer: Timer?
    nonisolated private static let hour = 18

    func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            MainActor.assumeIsolated { DailyRecapTimer.tick() }
        }
    }

    static func tick(now: Date = Date()) {
        guard UserDefaults.standard.bool(forKey: "dailyRecap"), isDue(now: now, last: UserDefaults.standard.object(forKey: "lastRecap") as? Date) else { return }
        UserDefaults.standard.set(now, forKey: "lastRecap")
        Recap.show(now: now)
    }

    /// After 6 PM and not yet today.
    nonisolated static func isDue(now: Date, last: Date?, calendar: Calendar = .current) -> Bool {
        guard calendar.component(.hour, from: now) >= hour else { return false }
        guard let last else { return true }
        return !calendar.isDate(last, inSameDayAs: now)
    }
}

/// The board as Markdown, for the clipboard or a Notion page.
enum BoardExport {
    static func markdown(_ item: BoardItem) -> String {
        var out = "## \(item.title)\n\n"
        switch item.content {
        case let .card(_, body, bullets, stat):
            if let stat, !stat.isEmpty { out += "**\(stat)**\n\n" }
            if let body, !body.isEmpty { out += body + "\n\n" }
            out += bullets.map { "- \($0)" }.joined(separator: "\n")
        case let .diagram(kind, nodes, edges):
            let label = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0.label) })
            if kind == .mindmap, !nodes.isEmpty {
                // The same tree the board draws, so every node sits under its own branch.
                let tree = DiagramLayout.tree(nodes, edges)
                func list(_ id: String, _ depth: Int) {
                    guard let node = nodes.first(where: { $0.id == id }) else { return }
                    let label = depth == 0 ? "**\(node.label)**" : node.label
                    let detail = node.detail.map { ": " + $0 } ?? ""
                    out += String(repeating: "  ", count: depth) + "- \(label)\(detail)\n"
                    for kid in tree.kids[id] ?? [] { list(kid, depth + 1) }
                }
                list(tree.root, 0)
            } else {
                out += nodes.enumerated().map { "\($0 + 1). \($1.label)" + ($1.detail.map { ": " + $0 } ?? "") }.joined(separator: "\n")
                let linked = edges.filter { $0.label != nil }
                if !linked.isEmpty {
                    out += "\n\n" + linked.map { "- \(label[$0.from] ?? $0.from) → \(label[$0.to] ?? $0.to): \($0.label ?? "")" }.joined(separator: "\n")
                }
            }
        case let .flashcards(cards):
            out += cards.map { "- **\($0.front)** — \($0.back)" }.joined(separator: "\n")
        case let .steps(steps):
            out += steps.enumerated().map { "\($0 + 1). `\($1.math)`" + ($1.note.map { " — " + $0 } ?? "") }.joined(separator: "\n")
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func markdown(_ items: [BoardItem]) -> String {
        items.map(markdown).joined(separator: "\n\n")
    }

    @MainActor
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
