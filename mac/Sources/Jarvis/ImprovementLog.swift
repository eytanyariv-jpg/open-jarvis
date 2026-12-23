import CryptoKit
import Foundation

/// A running log of how Jarvis did: each request, the tools it used and how long they took,
/// what failed, and when the user corrected or stopped it. A weekly review reads it and
/// proposes fixes. Kept on this Mac only, each line sealed with the Keychain key, 30 days,
/// secrets redacted. `Jarvis --export-log` prints it for the review.
@MainActor
final class ImprovementLog {
    static let shared = ImprovementLog()
    private let folder: URL?
    private let key: SymmetricKey?
    private var requestStarted: Date?

    init(folder: URL? = ImprovementLog.defaultFolder, key: SymmetricKey? = ActivityMemory.key()) {
        self.folder = folder
        self.key = key
        prune()
    }

    nonisolated static var defaultFolder: URL? { Vault.folder?.appendingPathComponent("log") }

    /// The last `days` days as plain JSON lines, oldest first.
    nonisolated static func export(days: Int, folder: URL? = defaultFolder, key: SymmetricKey? = ActivityMemory.key()) -> [String] {
        guard let folder, let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return [] }
        let cutoff = day.string(from: Date().addingTimeInterval(-Double(max(days, 1)) * 86_400))
        return files.filter { $0.pathExtension == "log" && $0.deletingPathExtension().lastPathComponent >= cutoff }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .flatMap { file -> [String] in
                let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
                return text.split(separator: "\n").compactMap { line in
                    Data(base64Encoded: String(line)).flatMap { Vault.open($0, key: key) }.map { String(decoding: $0, as: UTF8.self) }
                }
            }
    }

    /// The first words of a request arrived; times the reply from here.
    func began() { if requestStarted == nil { requestStarted = Date() } }

    /// The work ended without a logged reply: the next request times from its own start.
    func idle() { requestStarted = nil }

    func request(_ text: String, mode: String) {
        began()
        let corrected = Self.isCorrection(text)
        write(["event": corrected ? "correction" : "request", "text": Self.redact(text), "mode": mode])
    }

    func tool(_ name: String, seconds: Double, error: String?) {
        var entry: [String: Any] = ["event": "tool", "tool": name, "s": (seconds * 100).rounded() / 100]
        if let error { entry["error"] = Self.redact(String(error.prefix(300))) }
        write(entry)
    }

    /// What Jarvis said last, so "good answer" / "that was wrong" can rate it.
    private(set) var lastReply: String?

    /// His thumbs up or down on the last reply, for the weekly review.
    func rated(_ good: Bool, note: String? = nil) {
        var entry: [String: Any] = ["event": "rating", "good": good, "reply": Self.redact(String((lastReply ?? "").prefix(300)))]
        if let note, !note.isEmpty { entry["note"] = Self.redact(String(note.prefix(300))) }
        write(entry)
    }

    func reply(_ text: String) {
        if !text.isEmpty { lastReply = text }
        var entry: [String: Any] = ["event": "reply", "text": Self.redact(String(text.prefix(300)))]
        if let requestStarted { entry["s"] = (Date().timeIntervalSince(requestStarted) * 10).rounded() / 10 }
        requestStarted = nil
        write(entry)
    }

    func stopped(_ why: String) {
        // Otherwise the next reply would be timed from this request.
        requestStarted = nil
        write(["event": "stopped", "why": why])
    }

    /// One model call: how long it took and what it read from the cache, to see where time goes.
    func model(_ usage: [String: Any], seconds: Double, step: Int) {
        var entry: [String: Any] = ["event": "model", "s": (seconds * 100).rounded() / 100, "step": step]
        for key in ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens", "output_tokens"] {
            if let value = usage[key] as? Int { entry[key] = value }
        }
        write(entry)
    }

    /// What Jarvis noticed it got wrong, or a better way it found, in its own words.
    func lesson(_ text: String) { write(["event": "lesson", "text": Self.redact(text)]) }

    // MARK: Rules

    /// He is telling Jarvis it got something wrong.
    static func isCorrection(_ text: String) -> Bool {
        let lower = " " + text.lowercased() + " "
        return [" no no", " that's wrong", " that is wrong", " not that", " wrong ", " i said ", " i meant ", " stop ", " undo ", " you didn't", " that's not", " scratch that"]
            .contains { lower.contains($0) }
    }

    /// Strips keys, tokens, card-like numbers, emails and phone numbers.
    static func redact(_ text: String) -> String {
        var out = text
        let patterns = [
            #"(?<![A-Za-z])((sk|pk|rk|xox[abp]|ghp|gho|ops)[-_]|AKIA)[-_A-Za-z0-9]{8,}"#,
            #"[A-Za-z0-9_\-]{32,}"#,
            #"\b(?:\d[ -]?){12,19}\b"#,
            #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#,
            #"\+?\d[\d\s().\-]{8,}\d"#,
        ]
        for pattern in patterns {
            out = out.replacingOccurrences(of: pattern, with: "[redacted]", options: .regularExpression)
        }
        return out
    }

    // MARK: File

    nonisolated private static let day: DateFormatter = {
        let format = DateFormatter()
        format.dateFormat = "yyyy-MM-dd"
        format.locale = Locale(identifier: "en_US_POSIX")
        return format
    }()

    private func write(_ entry: [String: Any]) {
        guard let folder else { return }
        var entry = entry
        entry["at"] = ISO8601DateFormatter().string(from: Date())
        guard let data = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]),
              let sealed = Vault.seal(data, key: key) else { return }
        var line = Data(sealed.base64EncodedString().utf8)
        line.append(0x0A)
        let file = folder.appendingPathComponent(Self.day.string(from: Date()) + ".log")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: file) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        } else {
            try? line.write(to: file)
        }
    }

    private func prune() {
        guard let folder, let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        let cutoff = Self.day.string(from: Date().addingTimeInterval(-30 * 86_400))
        for file in files where file.pathExtension == "jsonl" || (file.pathExtension == "log" && file.deletingPathExtension().lastPathComponent < cutoff) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}
