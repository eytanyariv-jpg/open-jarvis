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

    @Published private(set) var warning: String?
    private var currentDay = Date()
    private var history: StoredRows<Span>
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
        let day = Date()
        history = Self.openDay(day)
        currentDay = day
        spans = history.values
        warning = history.warning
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
        if !Calendar.current.isDate(currentDay, inSameDayAs: now) {
            save()
            currentDay = now
            history = Self.openDay(now)
            warning = history.warning
            spans = history.values
        }
        guard !history.needsReload else { return }
        if var last = spans.last, last.app == name, last.title == title, now.timeIntervalSince(last.end) < Self.every * 3 {
            last.end = now
            spans[spans.count - 1] = last
        } else {
            spans.append(Span(app: name, title: title, start: now, end: now))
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
            let archived = Self.openDay(day)
            if let error = archived.warning { return error }
            let spans = Self.merged(archived.values)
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
        history.replace(with: spans)
        warning = history.warning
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

    private static func openDay(_ day: Date) -> StoredRows<Span> {
        StoredRows("activity history", at: file(day: day), key: key())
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
        if FileManager.default.fileExists(atPath: Self.folder.path) {
            do { try FileManager.default.removeItem(at: Self.folder) }
            catch {
                warning = "Couldn’t erase activity history. Check file access and retry."
                return
            }
        }
        currentDay = Date()
        history = Self.openDay(currentDay)
        warning = history.warning
    }

    // Swift initializes this once, including if multiple stores open together.
    nonisolated private static let profileKey = readOrCreateKey(at: Settings.configFolder.appendingPathComponent("vault.key")) {
        switch keychainKey() {
        case .found(let old): return old
        case .unreadable: return nil
        case .missing:
            // A restored profile may be waiting for its matching key.
            guard canInitialize(in: Settings.supportFolder) else { return nil }
            return SymmetricKey(size: .bits256)
        }
    }

    nonisolated static func key() -> SymmetricKey? { profileKey }

    nonisolated static func canInitialize(in folder: URL) -> Bool {
        func contains(_ location: URL, suffix: String) -> Bool {
            do { return try FileManager.default.contentsOfDirectory(atPath: location.path).contains { $0.hasSuffix(suffix) } }
            catch CocoaError.fileReadNoSuchFile { return false }
            catch CocoaError.fileNoSuchFile { return false }
            catch { return true } // Unverified. Leave this profile untouched.
        }
        return !contains(folder, suffix: ".sealed")
            && !contains(folder.appendingPathComponent("activity"), suffix: ".sealed")
            && !contains(folder.appendingPathComponent("log"), suffix: ".log")
    }

    /// Initialize only a missing file. Link the complete, owner-only file into
    /// place without overwriting a concurrent creator or a malformed original.
    nonisolated static func readOrCreateKey(at file: URL, initial: () -> SymmetricKey?) -> SymmetricKey? {
        let fs = FileManager.default
        func read() throws -> SymmetricKey? {
            let info = try fs.attributesOfItem(atPath: file.path)
            guard info[.type] as? FileAttributeType == .typeRegular else { return nil }
            let data = try Data(contentsOf: file)
            return data.count == 32 ? SymmetricKey(data: data) : nil
        }
        do { return try read() }
        catch CocoaError.fileReadNoSuchFile {}
        catch CocoaError.fileNoSuchFile {}
        catch { return nil }
        guard let candidate = initial(), candidate.bitCount == 256 else { return nil }
        let folder = file.deletingLastPathComponent()
        let stage = folder.appendingPathComponent(".vault-\(UUID().uuidString)")
        do {
            try fs.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard fs.createFile(atPath: stage.path, contents: candidate.withUnsafeBytes { Data($0) },
                                attributes: [.posixPermissions: 0o600]) else { return nil }
            defer { try? fs.removeItem(at: stage) }
            try fs.linkItem(at: stage, to: file)
            return candidate
        } catch {
            return try? read()
        }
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
