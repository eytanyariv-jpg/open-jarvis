import Foundation

/// A rough count of the time Jarvis saved him: each finished request is worth a little, each
/// screen action it did for him a bit more, and each job handed to the back office or a coding
/// agent the most. Kept per day on this Mac for 60 days; shown on the panel as this week's total.
@MainActor
final class Savings: ObservableObject {
    static let shared = Savings()
    @Published private(set) var days: [String: Double]
    private let defaults: UserDefaults
    private static let key = "savedSecondsByDay"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        days = defaults.dictionary(forKey: Self.key) as? [String: Double] ?? [:]
    }

    /// Seconds one finished request saved, from the tools it used.
    nonisolated static func estimate(tools: [String]) -> Double {
        var seconds = 20.0
        for tool in tools {
            switch tool {
            case "ask_jarvis", "start_claude": seconds += 300
            case "show_diagram", "show_steps", "show_flashcards", "export_board", "meeting_notes": seconds += 120
            case "take_note", "add_todo", "show_card", "calculate", "fill_login": seconds += 30
            case "click", "double_click", "type", "press_key", "hotkey", "open_app", "navigate", "set_text", "press_element", "run_applescript": seconds += 8
            default: seconds += 3
            }
        }
        return seconds
    }

    nonisolated static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// The key of a day that many days earlier. Counts calendar days: going back 24 hours at a time
    /// skips a day, or lands on one twice, where the clocks change.
    nonisolated static func dayKey(_ back: Int, before date: Date, calendar: Calendar = .current) -> String {
        let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: date) ?? date
        return dayKey(calendar.date(byAdding: .day, value: -back, to: noon) ?? noon, calendar: calendar)
    }

    func record(tools: [String], at date: Date = Date()) {
        let day = Self.dayKey(date)
        days[day, default: 0] += Self.estimate(tools: tools)
        // Keep two months.
        let cutoff = Self.dayKey(60, before: date)
        days = days.filter { $0.key >= cutoff }
        defaults.set(days, forKey: Self.key)
    }

    /// The last seven days including today.
    func week(until date: Date = Date()) -> Double {
        (0..<7).reduce(0) { $0 + (days[Self.dayKey($1, before: date)] ?? 0) }
    }

    nonisolated static func format(_ seconds: Double) -> String {
        let minutes = Int((seconds / 60).rounded())
        if minutes < 1 { return "under a minute" }
        if minutes < 60 { return "\(minutes) min" }
        let h = minutes / 60, m = minutes % 60
        return m == 0 ? "\(h) h" : "\(h) h \(m) min"
    }
}
