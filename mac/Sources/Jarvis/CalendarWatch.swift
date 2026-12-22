import AppKit
import Combine
import EventKit

/// A calendar event the side pill cares about: when it starts, where to join, and the docs linked in it.
struct UpcomingEvent: Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let joinURL: URL?
    let docs: [URL]
    let attendees: [String]
    let notes: String
}

/// Finds join links and docs in an event's URL, location and notes. Google puts HTML in notes.
enum CalendarLinks {
    private static let joinHosts = ["meet.google.com", "zoom.us", "teams.microsoft.com", "teams.live.com", "webex.com", "whereby.com", "around.co", "facetime.apple.com", "cal.com/video"]
    private static let docHosts = ["docs.google.com", "drive.google.com", "notion.so", "notion.site", "dropbox.com/paper", "coda.io", "quip.com", "pitch.com", "figma.com"]

    static func urls(in text: String) -> [URL] {
        let plain = text.replacingOccurrences(of: "href=\"([^\"]+)\"", with: "> $1 <", options: .regularExpression)
            .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&")
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        var seen = Set<String>()
        return detector.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)).compactMap { match in
            guard let url = match.url, url.scheme == "https" || url.scheme == "http" else { return nil }
            return seen.insert(url.absoluteString).inserted ? url : nil
        }
    }

    static func isJoin(_ url: URL) -> Bool { matches(url, joinHosts) }
    static func isDoc(_ url: URL) -> Bool { matches(url, docHosts) }

    private static func matches(_ url: URL, _ list: [String]) -> Bool {
        let text = ((url.host ?? "") + url.path).lowercased()
        return list.contains { entry in
            let host = entry.split(separator: "/").first.map(String.init) ?? entry
            let hostOK = url.host?.lowercased() == host || url.host?.lowercased().hasSuffix("." + host) == true
            return hostOK && (entry.contains("/") ? text.contains(entry) : true)
        }
    }

    /// The first join link and every doc link, from the most to the least likely places.
    static func split(url: URL?, location: String?, notes: String?) -> (join: URL?, docs: [URL]) {
        let all = (url.map { [$0] } ?? []) + urls(in: location ?? "") + urls(in: notes ?? "")
        return (all.first(where: isJoin), all.filter(isDoc))
    }
}

/// What the side pill offers on its own, most urgent first.
enum PillSuggestion: Equatable {
    /// Starts within five minutes.
    case meetingSoon(UpcomingEvent, minutes: Int)
    /// Started up to ten minutes ago and meeting mode is off.
    case meetingNow(UpcomingEvent)
    /// A call app is in front and meeting mode is off.
    case callApp(String)

    /// Dismissing hides this one only, not the next meeting.
    var key: String {
        switch self {
        case let .meetingSoon(event, _): return "soon:" + event.id
        case let .meetingNow(event): return "now:" + event.id
        case let .callApp(app): return "app:" + app
        }
    }

    var event: UpcomingEvent? {
        switch self {
        case let .meetingSoon(event, _), let .meetingNow(event): return event
        case .callApp: return nil
        }
    }

    static let callApps = ["zoom.us", "Microsoft Teams", "Microsoft Teams (work or school)", "FaceTime", "Webex", "Slack Huddle", "Around", "Whereby", "Google Meet"]

    static func pick(events: [UpcomingEvent], now: Date, frontApp: String?, inMeeting: Bool, dismissed: Set<String>) -> PillSuggestion? {
        var options: [PillSuggestion] = []
        for event in events.sorted(by: { $0.start < $1.start }) {
            let until = event.start.timeIntervalSince(now)
            if until > 0, until <= 5 * 60 {
                options.append(.meetingSoon(event, minutes: max(1, Int((until / 60).rounded(.up)))))
            } else if !inMeeting, until <= 0, until > -10 * 60, event.end > now {
                options.append(.meetingNow(event))
            }
        }
        if !inMeeting, let app = frontApp, callApps.contains(app) { options.append(.callApp(app)) }
        return options.first { !dismissed.contains($0.key) }
    }
}

/// Reads the Mac's calendars, which include Google Calendar once the Google account is added in
/// System Settings > Internet Accounts. Checks once a minute and whenever a calendar changes.
@MainActor
final class CalendarWatch: ObservableObject {
    static let shared = CalendarWatch()

    enum Access: Equatable { case unknown, denied, granted }

    @Published private(set) var access: Access = .unknown
    /// The next twelve hours, timed events only.
    @Published private(set) var events: [UpcomingEvent] = []
    /// Ticks every minute so countdowns and suggestions move on.
    @Published private(set) var now = Date()
    @Published private(set) var frontApp: String?

    private let store = EKEventStore()
    private var timer: Timer?
    private var watchers: [Any] = []

    var next: UpcomingEvent? { events.first { $0.end > now } }

    func start() {
        guard timer == nil else { return }
        frontApp = NSWorkspace.shared.frontmostApplication?.localizedName
        watchers.append(NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        })
        watchers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let name = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.localizedName
            MainActor.assumeIsolated { self?.frontApp = name }
        })
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        checkAccess(asking: false)
    }

    /// `asking` shows macOS's prompt; otherwise only an earlier answer counts.
    func checkAccess(asking: Bool) {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess, .authorized:
            access = .granted
            refresh()
        case .notDetermined where asking:
            store.requestFullAccessToEvents { [weak self] granted, _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.access = granted ? .granted : .denied
                        self?.refresh()
                    }
                }
            }
        case .notDetermined:
            access = .unknown
        default:
            access = .denied
        }
    }

    func refresh() {
        now = Date()
        guard access == .granted else { return }
        let predicate = store.predicateForEvents(withStart: now.addingTimeInterval(-60 * 60), end: now.addingTimeInterval(12 * 60 * 60), calendars: nil)
        let found = store.events(matching: predicate)
            .filter { !$0.isAllDay && $0.endDate > now && !Self.declined($0) }
            .sorted { $0.startDate < $1.startDate }
            .prefix(12)
            .map(Self.upcoming)
        if found != events { events = Array(found) }
    }

    private static func declined(_ event: EKEvent) -> Bool {
        event.attendees?.contains { $0.isCurrentUser && $0.participantStatus == .declined } ?? false
    }

    private static func upcoming(_ event: EKEvent) -> UpcomingEvent {
        let links = CalendarLinks.split(url: event.url, location: event.location, notes: event.notes)
        let people = (event.attendees ?? []).filter { !$0.isCurrentUser }.compactMap { $0.name ?? $0.url.absoluteString.replacingOccurrences(of: "mailto:", with: "") }
        let plain = (event.notes ?? "").replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        return UpcomingEvent(id: (event.calendarItemExternalIdentifier ?? event.eventIdentifier ?? UUID().uuidString) + "@\(Int(event.startDate.timeIntervalSince1970))",
                             title: event.title?.isEmpty == false ? event.title! : "Untitled event",
                             start: event.startDate, end: event.endDate,
                             joinURL: links.join, docs: links.docs, attendees: Array(people.prefix(8)),
                             notes: String(plain.prefix(1200)))
    }

    /// For "anything urgent before I sleep?": what starts between now and nine in the morning.
    func earlyEvents(now: Date = Date()) -> String {
        checkAccess(asking: false)
        guard access == .granted else { return "No calendar access on this Mac yet. Don't mention the calendar." }
        let found = store.events(matching: store.predicateForEvents(withStart: now, end: Self.nextNine(after: now), calendars: nil))
            .filter { !$0.isAllDay && $0.startDate > now && !Self.declined($0) }
            .sorted { $0.startDate < $1.startDate }
        guard !found.isEmpty else { return Self.nothingEarly }
        let format = DateFormatter()
        format.dateFormat = "EEE h:mm a"
        return "Before 9 AM: " + found.prefix(5).map { "\(format.string(from: $0.startDate)) \($0.title ?? "Untitled")" }.joined(separator: "; ") + ". Say only this, in a few words."
    }

    nonisolated static let nothingEarly = "Nothing starts before 9 AM, so there is nothing to say about their calendar. Don't mention it."

    nonisolated static func nextNine(after now: Date, calendar: Calendar = .current) -> Date {
        calendar.nextDate(after: now, matching: DateComponents(hour: 9, minute: 0, second: 0), matchingPolicy: .nextTime) ?? now.addingTimeInterval(12 * 3600)
    }

    /// Every event in a day range, all-day ones and every calendar included, as plain lines.
    func events(day: String?, days: Int?) -> String {
        // Never raises macOS's prompt from a tool: Jarvis could click Allow on it by itself.
        checkAccess(asking: false)
        guard access == .granted else {
            return "No calendar access on this Mac yet. Use ask_jarvis for their calendar, and tell them they can click Connect on the side pill's calendar row and then Allow themselves."
        }
        guard let range = Self.range(day: day, days: days, now: Date()) else {
            return "Couldn't read the day \"\(day ?? "")\". Use today, tomorrow, a weekday or YYYY-MM-DD."
        }
        let found = store.events(matching: store.predicateForEvents(withStart: range.start, end: range.end, calendars: nil))
            .filter { !Self.declined($0) }
            .sorted { $0.startDate < $1.startDate }
        let dayFormat = DateFormatter(), timeFormat = DateFormatter()
        dayFormat.dateFormat = "EEE MMM d"
        timeFormat.dateFormat = "h:mm a"
        let span = "\(dayFormat.string(from: range.start)) to \(dayFormat.string(from: range.end.addingTimeInterval(-1)))"
        guard !found.isEmpty else { return "Nothing on any calendar, \(span)." }
        let lines = found.prefix(60).map { event in
            let when = event.isAllDay ? "all day" : "\(timeFormat.string(from: event.startDate))-\(timeFormat.string(from: event.endDate))"
            let title = event.title?.isEmpty == false ? event.title! : "Untitled"
            return "\(dayFormat.string(from: event.startDate)), \(when): \(title) [\(event.calendar?.title ?? "calendar")]"
        }
        return "Events \(span):\n" + lines.joined(separator: "\n")
    }

    /// The days a calendar question covers: today, tomorrow, the next named weekday, or a date.
    nonisolated static func range(day: String?, days: Int?, now: Date, calendar: Calendar = .current) -> (start: Date, end: Date)? {
        let today = calendar.startOfDay(for: now)
        let word = (day ?? "today").trimmingCharacters(in: .whitespaces).lowercased()
        let start: Date?
        switch word {
        case "", "today": start = today
        case "tomorrow": start = calendar.date(byAdding: .day, value: 1, to: today)
        default:
            // English names whatever the calendar's language: a calendar with no locale says "Fri".
            let english = DateFormatter()
            english.locale = Locale(identifier: "en_US_POSIX")
            let names = (english.weekdaySymbols ?? []).map { $0.lowercased() }
            if let index = names.firstIndex(where: { $0 == word || $0.hasPrefix(word) && word.count >= 3 }) {
                let ahead = (index + 1 - calendar.component(.weekday, from: today) + 7) % 7
                start = calendar.date(byAdding: .day, value: ahead, to: today)
            } else {
                let format = DateFormatter()
                format.calendar = calendar
                format.timeZone = calendar.timeZone
                format.dateFormat = "yyyy-MM-dd"
                start = format.date(from: word).map { calendar.startOfDay(for: $0) }
            }
        }
        guard let start, let end = calendar.date(byAdding: .day, value: min(max(days ?? 1, 1), 14), to: start) else { return nil }
        return (start, end)
    }

    /// For Jarvis's prompt: what is coming up today, in plain lines.
    func agenda() -> String? {
        guard access == .granted, !events.isEmpty else { return nil }
        let format = DateFormatter()
        format.dateFormat = "h:mm a"
        return events.map { "\(format.string(from: $0.start)) to \(format.string(from: $0.end)): \($0.title)" + ($0.attendees.isEmpty ? "" : " with \($0.attendees.joined(separator: ", "))") }
            .joined(separator: "\n")
    }
}

/// Short prep notes per meeting, typed in the pill: ~/Library/Application Support/Open Jarvis/meeting-prep.
/// Plain Markdown so meeting mode and the home agent can read them.
enum MeetingPrep {
    static var folder: URL {
        let url = Settings.supportFolder.appendingPathComponent("meeting-prep", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func file(for event: UpcomingEvent) -> URL {
        let day = ISO8601DateFormatter.string(from: event.start, timeZone: .current, formatOptions: [.withFullDate])
        let slug = event.title.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }.reduce(into: "") { text, char in
            if !(char == "-" && text.last == "-") { text.append(char) }
        }.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return folder.appendingPathComponent("\(day)-\(slug.prefix(48)).md")
    }

    static func load(_ event: UpcomingEvent) -> String {
        guard let text = try? String(contentsOf: file(for: event), encoding: .utf8) else { return "" }
        return text.components(separatedBy: "\n---\n").dropFirst().joined(separator: "\n---\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func save(_ notes: String, for event: UpcomingEvent) {
        let header = "# \(event.title)\n\(event.start.formatted(date: .abbreviated, time: .shortened))" + (event.attendees.isEmpty ? "" : "\nWith: \(event.attendees.joined(separator: ", "))")
        try? (header + "\n---\n" + notes).write(to: file(for: event), atomically: true, encoding: .utf8)
    }
}
