import AppKit
import ApplicationServices
import CryptoKit
import Foundation
import Security

/// Optional local history of active apps and window titles. Recent titles can be
/// included in requests while enabled. Samples expire after 30 days.
@MainActor
final class ActivityMemory: ObservableObject {
    struct Span: Codable, Equatable {
        var app: String
        var title: String
        var start: Date
        var end: Date
        var minutes: Double { end.timeIntervalSince(start) / 60 }
    }

    static let shared = ActivityMemory()

    @Published var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "rememberActivity")
            enabled ? start() : stop()
        }
    }

    private var timer: Timer?
    private var spans: [Span] = []
    private var lastSaved = Date()
    private static let every: TimeInterval = 15
    private static let keepDays = 30
    private static let skippedApps = ["1password", "keychain access", "bitwarden", "lastpass", "dashlane", "passwords"]
    private static let skippedWords = ["private browsing", "incognito", "inprivate", "password", "bank", "chase", "wells fargo",
                                       "capital one", "amex", "american express", "paypal", "venmo", "robinhood", "schwab", "fidelity",
                                       "coinbase", "health", "patient", "1password"]

    private init() {
        enabled = UserDefaults.standard.bool(forKey: "rememberActivity")
        spans = Self.load(day: Date())
        if enabled { start() }
    }

    private func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.every, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.sample() } }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        sample()
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        save()
    }

    // MARK: Recording

    private func sample() {
        // Away from the Mac: nothing to remember.
        guard BackgroundHands.userIdle < 120, let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
        let name = app.localizedName ?? "?"
        let title = Self.windowTitle(pid: app.processIdentifier)
        guard !Self.isPrivate(app: name, title: title) else { return }
        let now = Date()
        if var last = spans.last, last.app == name, last.title == title, now.timeIntervalSince(last.end) < Self.every * 3 {
            last.end = now
            spans[spans.count - 1] = last
        } else {
            spans.append(Span(app: name, title: title, start: now, end: now))
        }
        if !Calendar.current.isDate(spans.first?.start ?? now, inSameDayAs: now) {
            spans = spans.filter { Calendar.current.isDate($0.start, inSameDayAs: now) }
        }
        if now.timeIntervalSince(lastSaved) > 120 { save() }
    }

    static func isPrivate(app: String, title: String) -> Bool {
        let text = (app + " " + title).lowercased()
        return skippedApps.contains { app.lowercased().contains($0) } || skippedWords.contains { text.contains($0) }
    }

    private static func windowTitle(pid: pid_t) -> String {
        let element = AXUIElementCreateApplication(pid)
        var window: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXFocusedWindowAttribute as CFString, &window) == .success,
              let window, CFGetTypeID(window) == AXUIElementGetTypeID() else { return "" }
        var title: CFTypeRef?
        AXUIElementCopyAttributeValue(window as! AXUIElement, kAXTitleAttribute as CFString, &title)
        return String(((title as? String) ?? "").prefix(120))
    }

    // MARK: Reading

    /// The last few hours, condensed, for every request: where the user's head is at.
    func recent(hours: Double = 3, limit: Int = 25) -> String? {
        guard enabled else { return nil }
        let since = Date().addingTimeInterval(-hours * 3600)
        let lines = Self.merged(spans.filter { $0.end > since && $0.minutes >= 0.5 }).suffix(limit).map(Self.line)
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// Today's windows, merged, for the daily recap.
    func today(since midnight: Date) -> [Span] {
        Self.merged(spans.filter { $0.end > midnight }.map { span in
            var span = span
            span.start = max(span.start, midnight)
            return span
        })
    }

    /// Searches the last `days` days for words, or summarizes them when there are none.
    func recall(_ query: String, days: Int) -> String {
        save()
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init).filter { $0.count > 2 }
        var out: [String] = []
        for back in 0..<max(1, min(days, Self.keepDays)) {
            guard let day = Calendar.current.date(byAdding: .day, value: -back, to: Date()) else { continue }
            let spans = Self.merged(Self.load(day: day))
            let hits = words.isEmpty ? spans.filter { $0.minutes >= 3 }
                : spans.filter { span in words.contains { (span.app + " " + span.title).lowercased().contains($0) } }
            out += hits.map(Self.line)
            if out.count > 120 { break }
        }
        if out.isEmpty { return "Nothing in the activity memory for that." }
        return out.prefix(120).joined(separator: "\n")
    }

    /// Back-to-back spans of the same window become one.
    static func merged(_ spans: [Span]) -> [Span] {
        var result: [Span] = []
        for span in spans {
            if var last = result.last, last.app == span.app, last.title == span.title, span.start.timeIntervalSince(last.end) < 300 {
                last.end = span.end
                result[result.count - 1] = last
            } else {
                result.append(span)
            }
        }
        return result
    }

    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE MMM d h:mm a"
        return formatter
    }()

    static func line(_ span: Span) -> String {
        "\(stamp.string(from: span.start)), \(Int(span.minutes.rounded())) min: \(span.app)\(span.title.isEmpty ? "" : " | " + span.title)"
    }

    // MARK: Storage (encrypted, local)

    private func save() {
        lastSaved = Date()
        guard !spans.isEmpty else { return }
        Self.store(spans, day: spans[0].start)
        Self.prune()
    }

    private static var folder: URL {
        Settings.supportFolder.appendingPathComponent("activity", isDirectory: true)
    }

    private static func file(day: Date) -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return folder.appendingPathComponent(formatter.string(from: day) + ".sealed")
    }

    private static func store(_ spans: [Span], day: Date) {
        guard let key = key(), let data = try? JSONEncoder().encode(spans), let sealed = try? AES.GCM.seal(data, using: key).combined else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? sealed.write(to: file(day: day), options: .atomic)
    }

    private static func load(day: Date) -> [Span] {
        guard let key = key(), let sealed = try? Data(contentsOf: file(day: day)), let box = try? AES.GCM.SealedBox(combined: sealed),
              let data = try? AES.GCM.open(box, using: key) else { return [] }
        return (try? JSONDecoder().decode([Span].self, from: data)) ?? []
    }

    private static func prune() {
        let cutoff = Date().addingTimeInterval(-Double(keepDays) * 86400)
        for url in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
            if date < cutoff { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// Deletes everything remembered so far.
    func forget() {
        spans = []
        try? FileManager.default.removeItem(at: Self.folder)
    }

    nonisolated(unsafe) private static var cachedKey: SymmetricKey?

    /// The key that seals activity memory, notes, to-dos and the improvement log. Kept in
    /// ~/.config/open-jarvis/vault.key (owner-only, like jarvis.env): a Keychain item asks again
    /// after every rebuild, which froze the app at launch and blocked the headless log export.
    nonisolated static func key(file: URL = Settings.configFolder.appendingPathComponent("vault.key")) -> SymmetricKey? {
        if let cachedKey { return cachedKey }
        if let data = try? Data(contentsOf: file), data.count == 32 {
            cachedKey = SymmetricKey(data: data)
            return cachedKey
        }
        // First run of this build: move the key out of the Keychain, or make one.
        // A Keychain key that exists but can't be read (Deny) must not be replaced by a new one:
        // the old data would never open again. Try again next launch instead.
        let key: SymmetricKey
        switch keychainKey() {
        case .found(let old): key = old
        case .missing: key = SymmetricKey(size: .bits256)
        case .unreadable: return nil
        }
        let fm = FileManager.default
        try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard fm.createFile(atPath: file.path, contents: key.withUnsafeBytes { Data($0) }, attributes: [.posixPermissions: 0o600]) else { return nil }
        cachedKey = key
        return key
    }

    private enum KeychainKey { case found(SymmetricKey), missing, unreadable }

    nonisolated private static func keychainKey() -> KeychainKey {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "local.jarvis.mac",
                                    kSecAttrAccount as String: "activity-memory-key"]
        var item: CFTypeRef?
        var read = query
        read[kSecReturnData as String] = true
        let status = SecItemCopyMatching(read as CFDictionary, &item)
        if status == errSecItemNotFound { return .missing }
        guard status == errSecSuccess, let data = item as? Data, data.count == 32 else { return .unreadable }
        return .found(SymmetricKey(data: data))
    }
}
