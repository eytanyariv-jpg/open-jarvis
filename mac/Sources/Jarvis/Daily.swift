import AppKit
import SwiftUI

/// The day's rhythm on the Mac: three quests for today (confetti when all are done), a short
/// welcome card the first time he's at the Mac each morning, a nudge at 7 PM when flashcards
/// are due, and a quiet warning at launch if something Jarvis needs is missing.
@MainActor
final class Daily: ObservableObject {
    struct Quest: Codable, Equatable, Identifiable {
        var id = UUID()
        var title: String
        var done = false
    }

    static let shared = Daily()
    @Published private(set) var quests: [Quest] = []
    @Published private(set) var welcome: [String]?
    private var questDay: String
    private let defaults: UserDefaults
    private var panel: NSPanel?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        questDay = defaults.string(forKey: "questDay") ?? ""
        if let data = defaults.data(forKey: "quests"), let saved = try? JSONDecoder().decode([Quest].self, from: data) { quests = saved }
        favorites = defaults.stringArray(forKey: "favorites") ?? []
    }

    // MARK: Quests

    /// Today's quests; yesterday's are dropped.
    func current(now: Date = Date()) -> [Quest] {
        questDay == Savings.dayKey(now) ? quests : []
    }

    func setQuests(_ titles: [String], now: Date = Date()) {
        questDay = Savings.dayKey(now)
        quests = titles.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.prefix(3).map { Quest(title: $0) }
        save()
    }

    /// Marks the first open quest whose title matches. True when that finished the set.
    @discardableResult
    func complete(_ words: String, now: Date = Date()) -> (found: Bool, allDone: Bool) {
        guard questDay == Savings.dayKey(now),
              let i = quests.firstIndex(where: { !$0.done && ($0.title.localizedCaseInsensitiveContains(words) || words.localizedCaseInsensitiveContains($0.title)) })
        else { return (false, false) }
        quests[i].done = true
        save()
        let allDone = quests.allSatisfy(\.done)
        if allDone { Immersion.shared.celebrate("All quests done!") } else { Chimes.play(.done) }
        return (true, allDone)
    }

    func describe(now: Date = Date()) -> String {
        let today = current(now: now)
        guard !today.isEmpty else { return "No quests set today." }
        return today.map { ($0.done ? "[x] " : "[ ] ") + $0.title }.joined(separator: "\n")
    }

    private func save() {
        defaults.set(questDay, forKey: "questDay")
        if let data = try? JSONEncoder().encode(quests) { defaults.set(data, forKey: "quests") }
    }

    // MARK: Favorites

    /// Requests he pinned, shown first on the panel to run in one click.
    @Published private(set) var favorites: [String] = []

    func pin(_ request: String) {
        let text = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        favorites = Array(([text] + favorites.filter { $0.caseInsensitiveCompare(text) != .orderedSame }).prefix(6))
        defaults.set(favorites, forKey: "favorites")
    }

    func unpin(_ words: String) -> Int {
        let before = favorites.count
        favorites.removeAll { words.isEmpty || $0.localizedCaseInsensitiveContains(words) }
        defaults.set(favorites, forKey: "favorites")
        return before - favorites.count
    }

    /// One line from his own notes for the morning card, a different one each day.
    nonisolated static func quote(from lines: [String], day: String) -> String? {
        let usable = lines.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "-•* ").union(.whitespaces)) }
            .filter { $0.count >= 20 && $0.count <= 120 }
        guard !usable.isEmpty else { return nil }
        let seed = day.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0x7fffffff }
        return usable[seed % usable.count]
    }

    // MARK: Clock

    private var ticker: Timer?
    private var wakeWatcher: NSObjectProtocol?

    func start() {
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in MainActor.assumeIsolated { Daily.shared.tick() } }
        // The Mac waking or unlocking is "he's here".
        wakeWatcher = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Daily.shared.greetIfFirstToday() }
        }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            self?.warnIfUnhealthy()
            self?.greetIfFirstToday()
        }
    }

    func tick(now: Date = Date()) {
        if Self.isOnceDaily(now: now, hour: 19, last: defaults.object(forKey: "lastCardsNudge") as? Date) {
            defaults.set(now, forKey: "lastCardsNudge")
            let due = StudyDecks.shared.due(at: now).count
            if due > 0 { Toasts.shared.show("\(due) flashcard\(due == 1 ? "" : "s") due", detail: "Say \"review my cards\".", icon: "rectangle.on.rectangle.angled", tint: .green, seconds: 10) }
        }
    }

    /// Past the hour and not yet today.
    nonisolated static func isOnceDaily(now: Date, hour: Int, last: Date?, calendar: Calendar = .current) -> Bool {
        guard calendar.component(.hour, from: now) >= hour else { return false }
        guard let last else { return true }
        return !calendar.isDate(last, inSameDayAs: now)
    }

    // MARK: Health light

    /// Only things that break Jarvis; a missing profile or a pause is not a warning.
    nonisolated static let critical: Set<String> = ["Microphone", "Accessibility", "Screen Recording"]

    func warnIfUnhealthy() {
        let bad = SelfCheck.run().filter { !$0.ok && (Self.critical.contains($0.name) || $0.name.hasSuffix(" key")) }
        guard !bad.isEmpty else { return }
        Toasts.shared.show("\(bad.count) thing\(bad.count == 1 ? "" : "s") to fix", detail: bad.map(\.name).joined(separator: ", ") + ". Say \"run a self check\".",
                           icon: "exclamationmark.triangle.fill", tint: .orange, seconds: 12)
    }

    // MARK: Morning welcome

    func greetIfFirstToday(now: Date = Date()) {
        let hour = Calendar.current.component(.hour, from: now)
        guard Settings.morningWelcome, (5..<12).contains(hour), defaults.string(forKey: "lastWelcome") != Savings.dayKey(now) else { return }
        defaults.set(Savings.dayKey(now), forKey: "lastWelcome")
        showWelcome(Self.welcomeLines(now: now, todos: JarvisTasks.shared.items.filter { $0.kind == .todo && $0.state != .done }.map(\.title),
                                      timers: Rhythm.shared.timers.count, streak: Rhythm.shared.streak(until: now),
                                      due: StudyDecks.shared.due(at: now).count, quests: current(now: now).map(\.title))
                    + (Self.quote(from: JarvisNotes.shared.notes.flatMap { $0.text.components(separatedBy: .newlines) }, day: Savings.dayKey(now)).map { ["“\($0)”"] } ?? []))
    }

    nonisolated static func welcomeLines(now: Date, todos: [String], timers: Int, streak: Int, due: Int, quests: [String]) -> [String] {
        let hour = Calendar.current.component(.hour, from: now)
        var lines = [hour < 12 ? "Good morning, \(Settings.firstName)." : "Welcome back, \(Settings.firstName).", now.formatted(.dateTime.weekday(.wide).month(.wide).day())]
        if !quests.isEmpty { lines.append("Quests: " + quests.joined(separator: " · ")) }
        else if !todos.isEmpty { lines.append("\(todos.count) to-do\(todos.count == 1 ? "" : "s"), first: \(todos[0])") }
        if streak > 0 { lines.append("\(streak)-day focus streak. Keep it going.") }
        if due > 0 { lines.append("\(due) flashcard\(due == 1 ? "" : "s") due") }
        if timers > 0 { lines.append("\(timers) timer\(timers == 1 ? "" : "s") running") }
        lines.append("Say \"good morning\" for your brief.")
        return lines
    }

    private func showWelcome(_ lines: [String]) {
        guard panel == nil, let screen = NSScreen.main else { return }
        let size = CGSize(width: 460, height: 380)
        let frame = CGRect(x: screen.frame.midX - size.width / 2, y: screen.frame.midY - size.height / 2 + 80, width: size.width, height: size.height)
        let host = NSHostingView(rootView: WelcomeView(model: self))
        host.sizingOptions = []
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = host
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.level = .statusBar
        panel.sharingType = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.orderFrontRegardless()
        self.panel = panel
        withAnimation(Motion.spring(0.6)) { welcome = lines }
        Chimes.play(.wake)
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 9_000_000_000)
            self?.closeWelcome()
        }
    }

    func closeWelcome() {
        withAnimation(.easeOut(duration: 0.4)) { welcome = nil }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            self?.panel?.orderOut(nil)
            self?.panel = nil
        }
    }
}

private struct WelcomeView: View {
    @ObservedObject var model: Daily

    var body: some View {
        ZStack {
            if let lines = model.welcome {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 10) {
                        FlameShape().fill(Brand.gradient).frame(width: 22, height: 30)
                        Text(lines[0]).font(.system(size: 24, weight: .bold, design: .rounded))
                    }
                    ForEach(Array(lines.dropFirst().enumerated()), id: \.offset) { index, line in
                        Text(line)
                            .font(.system(size: index == 0 ? 13 : 14, weight: index == 0 ? .medium : .regular))
                            .foregroundStyle(index == 0 ? .secondary : .primary)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .padding(24)
                .frame(width: 420, alignment: .leading)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Brand.flame.opacity(0.4), lineWidth: 1))
                .shadow(color: .black.opacity(0.3), radius: 20, y: 8)
                .onTapGesture { model.closeWelcome() }
                .transition(.scale(scale: 0.92).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
