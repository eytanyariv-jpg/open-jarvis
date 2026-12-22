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

    /// "45 min", "1 h 30 min", "90 sec" for a length in minutes.
    nonisolated static func length(_ minutes: Double) -> String {
        let seconds = Int((minutes * 60).rounded())
        if seconds % 60 != 0 { return seconds < 120 ? "\(seconds) sec" : "\(seconds / 60) min \(seconds % 60) sec" }
        return Savings.format(Double(seconds))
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

    nonisolated static func streak(_ days: Set<String>, until date: Date, calendar: Calendar = .current) -> Int {
        func finished(_ back: Int) -> Bool { days.contains(Savings.dayKey(back, before: date, calendar: calendar)) }
        let start = finished(0) ? 0 : 1
        var count = 0
        while finished(start + count) { count += 1 }
        return count
    }

    private func save() {
        if let data = try? JSONEncoder().encode(timers) { defaults.set(data, forKey: "timers") }
    }

    /// "set a timer for 10 minutes", "remind me to call Bob in an hour and a half": minutes and a label.
    /// Runs with no model to catch a mistake, so anything it can't account for in full is nil and
    /// goes to Claude: "cancel my 10 minute timer", "twenty or thirty minutes", "every 10 minutes".
    nonisolated static func spoken(_ phrase: String) -> (minutes: Double, label: String)? {
        var said = phrase.lowercased().replacingOccurrences(of: "-", with: " ").split(whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".,!?")) }.filter { !$0.isEmpty }
        if said.first == "please" { said.removeFirst() }
        let words = said
        guard words.count <= 16, words.contains("timer") || words.contains("remind"),
              let found = words.indices.lazy.compactMap({ i in duration(words, at: i).map { (start: i, minutes: $0.minutes, end: $0.end) } }).first,
              found.minutes > 0, found.minutes <= 24 * 60 else { return nil }
        let before = Array(words[..<found.start])
        var after = Array(words[found.end...])

        guard before.first.map({ ["set", "start", "timer", "remind", "give", "create"].contains($0) }) ?? true else { return nil }
        var label: [String] = []
        if before.starts(with: ["remind", "me", "to"]), before.last == "in" {
            // "remind me to call mom in 10 minutes"
            label = Array(before.dropFirst(3).dropLast())
            guard !label.isEmpty else { return nil }
        } else {
            let plain: Set<String> = ["set", "start", "give", "create", "remind", "me", "a", "an", "the", "another", "new", "timer", "for", "in", "of", "to"]
            guard before.allSatisfy(plain.contains) else { return nil }
        }

        if after.starts(with: ["from", "now"]) { after.removeFirst(2) }
        // Quick commands drop a closing "now".
        if after == ["from"] { after = [] }
        if after.first == "timer" { after.removeFirst() }
        if after.last == "please" { after.removeLast() }
        if let lead = after.first {
            guard label.isEmpty, ["for", "to", "about", "that", "called", "named"].contains(lead), after.count > 1,
                  !after.indices.contains(where: { duration(after, at: $0) != nil }) else { return nil }
            label = Array(after.dropFirst())
        }
        let text = label.joined(separator: " ")
        return (found.minutes, text.isEmpty ? "Timer" : text.prefix(1).uppercased() + text.dropFirst())
    }

    /// A length of time that starts at `start`, in minutes, and the index after it: "forty five
    /// minutes", "2 and a half hours", "half an hour", "an hour and 20 minutes".
    nonisolated private static func duration(_ words: [String], at start: Int) -> (minutes: Double, end: Int)? {
        func word(_ i: Int) -> String? { i < words.count ? words[i] : nil }
        func unit(_ i: Int) -> Double? {
            switch word(i) {
            case "s", "sec", "secs", "second", "seconds": return 1 / 60
            case "m", "min", "mins", "minute", "minutes": return 1
            case "h", "hr", "hrs", "hour", "hours": return 60
            default: return nil
            }
        }
        func half(_ i: Int) -> Bool { word(i) == "and" && word(i + 1) == "a" && word(i + 2) == "half" }

        if word(start) == "half" || (word(start) == "a" && word(start + 1) == "half") {
            var i = start + (word(start) == "half" ? 1 : 2)
            if word(i) == "a" || word(i) == "an" { i += 1 }
            return unit(i).map { (0.5 * $0, i + 1) }
        }
        guard let number = Self.number(words, at: start) else { return nil }
        var i = number.end, amount = number.value
        if half(i), unit(i + 3) != nil { amount += 0.5; i += 3 }
        guard let size = unit(i) else { return nil }
        var minutes = amount * size
        i += 1
        if half(i) { return (minutes + 0.5 * size, i + 3) }
        // The smaller part, if there is one: "and 20 minutes", "30 seconds".
        let next = word(i) == "and" ? i + 1 : i
        if let more = Self.number(words, at: next), let smaller = unit(more.end), smaller < size {
            minutes += more.value * smaller
            i = more.end + 1
        }
        return (minutes, i)
    }

    /// "45", "1.5", "a", "forty", "forty five".
    nonisolated private static func number(_ words: [String], at i: Int) -> (value: Double, end: Int)? {
        guard i < words.count else { return nil }
        let small = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen",
                     "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
        let tens = ["twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]
        let word = words[i]
        if word.first?.isNumber == true { return Double(word).map { ($0, i + 1) } }
        if word == "a" || word == "an" { return (1, i + 1) }
        if let index = small.firstIndex(of: word) { return (Double(index + 1), i + 1) }
        guard let index = tens.firstIndex(of: word) else { return nil }
        let value = Double(index + 2) * 10
        if i + 1 < words.count, let one = small.prefix(9).firstIndex(of: words[i + 1]) { return (value + Double(one + 1), i + 2) }
        return (value, i + 1)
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
