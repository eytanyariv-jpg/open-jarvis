import AppKit
import SwiftUI

/// Timers, focus sessions with a daily streak, and the HUD that shows them at the screen's corner.
/// Timers survive a restart; when one ends it chimes and an edge card says which.
@MainActor
final class Rhythm: ObservableObject {
    struct Countdown: Codable, Identifiable, Equatable {
        var id = UUID()
        var label: String
        var ends: Date
        var focus = false
    }

    static let shared = Rhythm()
    @Published private(set) var timers: [Countdown] = []
    /// Days (yyyy-MM-dd) with at least one finished focus session.
    @Published private(set) var focusDays: Set<String> = []
    @Published var hud = Settings.hud { didSet { Settings.hud = hud; hud ? HUD.shared.show() : HUD.shared.hide() } }
    private var ticker: Timer?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: "timers"), let saved = try? JSONDecoder().decode([Countdown].self, from: data) { timers = saved }
        focusDays = Set(defaults.stringArray(forKey: "focusDays") ?? [])
    }

    func start() {
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in MainActor.assumeIsolated { Rhythm.shared.tick() } }
        if hud { HUD.shared.show() }
    }

    // MARK: Timers

    @discardableResult
    func add(minutes: Double, label: String, focus: Bool = false, now: Date = Date()) -> Countdown {
        add(at: now.addingTimeInterval(max(0.25, min(minutes, 24 * 60)) * 60), label: label, focus: focus)
    }

    @discardableResult
    func add(at ends: Date, label: String, focus: Bool = false) -> Countdown {
        let timer = Countdown(label: label.isEmpty ? "Timer" : label, ends: ends, focus: focus)
        timers.append(timer)
        timers.sort { $0.ends < $1.ends }
        save()
        return timer
    }

    /// When a clock time comes next, or on the day given. The model got the minutes wrong by an hour
    /// now and then, so the app works it out.
    nonisolated static func clockTime(_ time: String, date: String? = nil, now: Date = Date(), calendar: Calendar = .current) throws -> Date {
        let text = time.lowercased().filter { !$0.isWhitespace && $0 != "." }
        guard let match = text.wholeMatch(of: #/(\d{1,2})(?::(\d{2}))?(am|pm)?/#), var hour = Int(match.1), let minute = Int(match.2 ?? "0"),
              minute < 60, match.2 != nil || match.3 != nil, hour < 24, match.3 == nil || (1...12).contains(hour) else {
            throw ActionError("Couldn't read the time \"\(time)\". Give it as HH:MM, like 17:00")
        }
        if let half = match.3 { hour = hour % 12 + (half == "pm" ? 12 : 0) }
        guard let date, !date.isEmpty else {
            guard let next = calendar.nextDate(after: now, matching: DateComponents(hour: hour, minute: minute, second: 0), matchingPolicy: .nextTime) else { throw ActionError("Couldn't work out that time") }
            return next
        }
        let parts = date.split(separator: "-").compactMap { Int($0) }
        let day = DateComponents(year: parts.first, month: parts.dropFirst().first, day: parts.last, hour: hour, minute: minute)
        guard parts.count == 3, day.isValidDate(in: calendar), let ends = calendar.date(from: day) else { throw ActionError("Couldn't read the date \"\(date)\". Give it as YYYY-MM-DD") }
        guard ends > now else { throw ActionError("That time has already passed. Nothing was set") }
        return ends
    }

    /// What was really set, for Jarvis to say back: "5:00 PM tomorrow".
    nonisolated static func confirmation(_ timer: Countdown, now: Date = Date(), calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: timer.ends)).day ?? 0
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = calendar
        format.timeZone = calendar.timeZone
        format.dateFormat = "h:mm a"
        let time = format.string(from: timer.ends)
        format.dateFormat = "EEEE, MMMM d"
        let day = days == 0 ? "today" : days == 1 ? "tomorrow" : "on \(format.string(from: timer.ends))"
        return "Timer \"\(timer.label)\" goes off at \(time) \(day), \(remaining(timer, now: now)) from now. Confirm in a few words, with this time or length and no other."
    }

    /// Cancels timers whose label contains the words, or all when empty. How many went.
    @discardableResult
    func cancel(_ words: String) -> Int {
        let before = timers.count
        timers.removeAll { words.isEmpty || $0.label.localizedCaseInsensitiveContains(words) }
        save()
        return before - timers.count
    }

    func tick(now: Date = Date()) {
        let due = timers.filter { $0.ends <= now }
        guard !due.isEmpty else { return }
        timers.removeAll { $0.ends <= now }
        save()
        for timer in due {
            Chimes.play(.needsYou)
            if timer.focus {
                markFocus(on: now)
                Toasts.shared.show("Focus done: \(timer.label)", detail: "Streak: \(streak(until: now)) day\(streak(until: now) == 1 ? "" : "s"). Tell Jarvis what got done.", icon: "flame.fill", seconds: 12)
            } else {
                Toasts.shared.show("Timer: \(timer.label)", icon: "timer", tint: Brand.gold, seconds: 10)
            }
        }
    }

    nonisolated static func remaining(_ timer: Countdown, now: Date = Date()) -> String {
        let seconds = max(0, Int(timer.ends.timeIntervalSince(now).rounded()))
        if seconds >= 3600 { return "\(seconds / 3600)h \((seconds % 3600) / 60)m" }
        if seconds >= 60 { return "\(Int((Double(seconds) / 60).rounded(.up)))m" }
        return "\(seconds)s"
    }

    func describe(now: Date = Date()) -> String {
        timers.isEmpty ? "No timers running." : timers.map { "\($0.focus ? "Focus" : "Timer") \"\($0.label)\": \(Self.remaining($0, now: now)) left" }.joined(separator: "; ")
    }

    // MARK: Focus streak

    func markFocus(on date: Date) {
        focusDays.insert(Savings.dayKey(date))
        defaults.set(Array(focusDays), forKey: "focusDays")
    }

    /// Days in a row with a finished focus session, ending today (or yesterday, so the streak
    /// isn't lost before today's session).
    func streak(until date: Date = Date()) -> Int {
        Self.streak(focusDays, until: date)
    }

    nonisolated static func streak(_ days: Set<String>, until date: Date) -> Int {
        var day = date
        if !days.contains(Savings.dayKey(day)) { day = day.addingTimeInterval(-86400) }
        var count = 0
        while days.contains(Savings.dayKey(day)) {
            count += 1
            day = day.addingTimeInterval(-86400)
        }
        return count
    }

    private func save() {
        if let data = try? JSONEncoder().encode(timers) { defaults.set(data, forKey: "timers") }
    }

    /// "set a timer for 10 minutes", "timer 5 min for tea", "remind me in 20 minutes": minutes and a label.
    nonisolated static func spoken(_ phrase: String) -> (minutes: Double, label: String)? {
        let words = phrase.lowercased().split(separator: " ").map(String.init)
        guard words.contains(where: { $0 == "timer" || $0 == "remind" }), words.count <= 12 else { return nil }
        let numbers: [String: Double] = ["a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "ten": 10, "fifteen": 15,
                                         "twenty": 20, "thirty": 30, "forty": 40, "forty-five": 45, "sixty": 60, "half": 0.5]
        for (i, word) in words.enumerated() where i + 1 < words.count {
            guard let value = Double(word) ?? numbers[word] else { continue }
            let unit = words[i + 1]
            let minutes: Double
            if unit.hasPrefix("sec") { minutes = value / 60 }
            else if unit.hasPrefix("min") { minutes = value }
            else if unit.hasPrefix("hour") || unit.hasPrefix("hr") { minutes = value * 60 }
            else if word == "half", unit == "an", words.count > i + 2, words[i + 2].hasPrefix("hour") { minutes = 30 }
            else { continue }
            var label = ""
            if let f = words.lastIndex(of: "for"), f > i + 1 { label = words[(f + 1)...].joined(separator: " ") }
            else if let t = words.lastIndex(of: "to"), t > i + 1 { label = words[(t + 1)...].joined(separator: " ") }
            return (minutes, label.isEmpty ? "Timer" : label.prefix(1).uppercased() + label.dropFirst())
        }
        return nil
    }
}

/// A small glass strip at the top left of the screen: the time, timers, focus streak, open to-dos
/// and time saved today. Click-through, out of screenshots, updated every half minute.
@MainActor
final class HUD {
    static let shared = HUD()
    private var panel: NSPanel?

    func show() {
        guard panel == nil, let screen = NSScreen.main else { return }
        let size = CGSize(width: 360, height: 34)
        let frame = CGRect(x: screen.visibleFrame.minX + 12, y: screen.visibleFrame.maxY - size.height - 8, width: size.width, height: size.height)
        let host = NSHostingView(rootView: HUDView(rhythm: .shared, savings: .shared, tasks: .shared))
        host.sizingOptions = []
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = host
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.level = .statusBar
        panel.sharingType = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.orderFrontRegardless()
        self.panel = panel
    }

    func hide() {
        panel?.orderOut(nil)
        panel = nil
    }
}

private struct HUDView: View {
    @ObservedObject var rhythm: Rhythm
    @ObservedObject var savings: Savings
    @ObservedObject var tasks: JarvisTasks
    @ObservedObject var daily = Daily.shared

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            HStack(spacing: 12) {
                Label(context.date.formatted(date: .omitted, time: .shortened), systemImage: "clock")
                if let next = rhythm.timers.first {
                    Label("\(next.label) \(Rhythm.remaining(next, now: context.date))", systemImage: next.focus ? "scope" : "timer")
                        .foregroundStyle(Brand.gold)
                }
                let quests = daily.current(now: context.date)
                if !quests.isEmpty { Label("\(quests.filter(\.done).count)/\(quests.count)", systemImage: "star.fill").foregroundStyle(Brand.gold) }
                let open = tasks.items.filter { $0.kind == .todo && $0.state != .done }.count
                if open > 0 { Label("\(open)", systemImage: "checklist") }
                let streak = rhythm.streak(until: context.date)
                if streak > 0 { Label("\(streak)", systemImage: "flame.fill").foregroundStyle(Brand.flame) }
                if Pause.isOn { Label("Stopped", systemImage: "stop.circle.fill").foregroundStyle(.red) }
                if Settings.whisperAtNight, Personality.isQuietHours(context.date) { Image(systemName: "moon.fill").foregroundStyle(.indigo) }
                if Settings.walkMode { Image(systemName: "figure.walk").foregroundStyle(.teal) }
                Spacer(minLength: 0)
            }
            .labelStyle(.titleAndIcon)
            .font(.system(size: 11.5, weight: .medium, design: .rounded))
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 1))
        }
    }
}
