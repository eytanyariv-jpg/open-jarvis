import AVFoundation
import AppKit
import ScreenCaptureKit
import Speech
import SwiftUI

// Meeting mode: Jarvis sits in on a call. It hears both sides (the mic is "Me", the Mac's own
// sound, that is Zoom, Meet, FaceTime, is "Them"), shows live talking points and follow-up
// questions in a small window that screen sharing can't see, saves the transcript as Markdown
// where the back office can read it, and gives the action items when the meeting ends.
// It never speaks and never sends anything.

// MARK: - The record

/// What was said, in order, and what Jarvis made of it. Pure, so it can be tested.
struct MeetingRecord: Equatable {
    struct Line: Equatable, Codable {
        var speaker: String
        var text: String
        /// Seconds since the meeting started.
        var at: TimeInterval
    }

    struct ActionItem: Equatable, Codable {
        var task: String
        var owner: String
        var due: String?
        /// He owns it, so it goes on his task sheet.
        var isMine: Bool { [Settings.userName.lowercased(), Settings.firstName.lowercased(), "me", "i", "you", ""].contains(owner.lowercased().trimmingCharacters(in: .whitespaces)) }
    }

    struct Summary: Equatable {
        var title: String
        var summary: String
        var decisions: [String] = []
        var actionItems: [ActionItem] = []
        var followUps: [String] = []
        var openQuestions: [String] = []
    }

    var title: String
    var goal: String = ""
    var started: Date
    var ended: Date?
    var lines: [Line] = []
    var summary: Summary?

    /// Folder for meeting files: plain Markdown so the back office (Claude Code in ~/work) can read
    /// them. Unlike notes these are not sealed; the folder is private to this user.
    nonisolated static var folder: URL? { Vault.folder?.appendingPathComponent("meetings") }

    var fileName: String {
        let stamp = Self.stampFormat.string(from: started)
        return "\(stamp)-\(Self.slug(summary?.title ?? title)).md"
    }

    /// How the meeting is introduced to the model.
    var heading: String { "MEETING: \(title)" + (goal.isEmpty ? "" : "\nTHE USER'S GOAL: \(goal)") }

    /// Where to save: the file already in use for this meeting, or a name no other meeting has.
    /// Two short ones can start in the same minute, and the second must not replace the first.
    func file(in folder: URL, using current: URL?) -> URL {
        let base = (fileName as NSString).deletingPathExtension
        var file = folder.appendingPathComponent(fileName), copy = 2
        while file.path != current?.path, FileManager.default.fileExists(atPath: file.path) {
            file = folder.appendingPathComponent("\(base)-\(copy).md")
            copy += 1
        }
        return file
    }

    nonisolated static let stampFormat: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd-HHmm"
        return format
    }()

    nonisolated static func slug(_ text: String) -> String {
        let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }.prefix(6)
        return words.isEmpty ? "meeting" : words.joined(separator: "-")
    }

    nonisolated static func clock(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        return String(format: "%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }

    /// The transcript as lines a model or a person can read.
    func transcript(last seconds: TimeInterval? = nil) -> String {
        let from = seconds.map { (lines.last?.at ?? 0) - $0 } ?? -1
        return lines.filter { $0.at >= from }.map { "[\(Self.clock($0.at))] \($0.speaker): \($0.text)" }.joined(separator: "\n")
    }

    var wordCount: Int { lines.reduce(0) { $0 + $1.text.split(separator: " ").count } }

    /// The file: front matter, what Jarvis made of it, then every line.
    func markdown() -> String {
        let iso = ISO8601DateFormatter()
        let minutes = Int(((ended ?? Date()).timeIntervalSince(started) / 60).rounded())
        var out = "---\ntitle: \(Self.oneLine(summary?.title ?? title))\nstarted: \(iso.string(from: started))\n"
        if let ended { out += "ended: \(iso.string(from: ended))\n" }
        out += "minutes: \(minutes)\nsource: jarvis-mac meeting mode\n---\n\n# \(summary?.title ?? title)\n\n"
        if !goal.isEmpty { out += "Goal: \(goal)\n\n" }
        if let summary {
            out += "## Summary\n\n\(summary.summary)\n\n"
            func list(_ heading: String, _ items: [String]) {
                guard !items.isEmpty else { return }
                out += "## \(heading)\n\n" + items.map { "- \($0)" }.joined(separator: "\n") + "\n\n"
            }
            list("Decisions", summary.decisions)
            if !summary.actionItems.isEmpty {
                out += "## Action items\n\n" + summary.actionItems.map { item in
                    "- [ ] \(item.task) (\(item.owner.isEmpty ? Settings.userName : item.owner)\(item.due.map { ", \($0)" } ?? ""))"
                }.joined(separator: "\n") + "\n\n"
            }
            list("Follow-ups", summary.followUps)
            list("Open questions", summary.openQuestions)
        } else if ended == nil {
            out += "_Meeting in progress; summary comes when it ends._\n\n"
        }
        out += "## Transcript\n\n" + (lines.isEmpty ? "_Nothing heard._" : transcript()) + "\n"
        return out
    }

    nonisolated static func oneLine(_ text: String) -> String {
        text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: ":", with: " -")
    }

    /// Reads the model's JSON summary. Nil when it isn't usable.
    nonisolated static func parseSummary(_ text: String) -> Summary? {
        guard let json = jsonObject(text), let summary = json["summary"] as? String, !summary.isEmpty else { return nil }
        func strings(_ key: String) -> [String] { (json[key] as? [Any] ?? []).compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } }
        let items = (json["action_items"] as? [[String: Any]] ?? []).compactMap { raw -> ActionItem? in
            guard let task = (raw["task"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !task.isEmpty else { return nil }
            let due = (raw["due"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return ActionItem(task: task, owner: raw["owner"] as? String ?? "", due: due)
        }
        let title = (json["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Meeting"
        return Summary(title: title, summary: summary, decisions: strings("decisions"), actionItems: items,
                       followUps: strings("follow_ups"), openQuestions: strings("open_questions"))
    }

    nonisolated static func jsonObject(_ text: String) -> [String: Any]? {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(text[start...end].utf8)) as? [String: Any]
    }
}

// MARK: - Live coaching

/// The cards Jarvis shows during the meeting.
struct CoachCard: Identifiable, Equatable {
    enum Kind: String { case ask, say, fact, careful }
    var id = UUID()
    var kind: Kind
    var text: String
    var at = Date()

    var symbol: String {
        switch kind {
        case .ask: return "questionmark.bubble"
        case .say: return "text.bubble"
        case .fact: return "number"
        case .careful: return "exclamationmark.triangle"
        }
    }

    var label: String {
        switch kind {
        case .ask: return "Ask"
        case .say: return "Bring up"
        case .fact: return "Fact"
        case .careful: return "Careful"
        }
    }
}

enum MeetingCoach {
    /// Fast enough for a live call, sharp enough to be worth a glance.
    nonisolated static let liveModel = "claude-sonnet-5-5"
    /// The wrap-up after: one call, worth the best model.
    nonisolated static let summaryModel = ClaudeClient.model

    /// When to ask for new cards: they just asked a question, or enough was said since the last cards.
    nonisolated static func shouldCoach(newWords: Int, sinceLast: TimeInterval, lastLine: MeetingRecord.Line?, busy: Bool) -> Bool {
        guard !busy, sinceLast >= 8 else { return false }
        if let line = lastLine, line.speaker == "Them", line.text.hasSuffix("?"), newWords >= 4 { return true }
        return newWords >= 60 || (newWords >= 20 && sinceLast >= 45)
    }

    nonisolated static let livePrompt = """
    You are Jarvis, sitting in on \(Settings.userName)'s live meeting.\(Settings.aboutLine) They glance at a small window beside the call, so every word counts.
    The transcript comes from on-device dictation: "Me" is \(Settings.userName)'s mic, "Them" is everyone else on the call. Expect mishearings; read them generously.
    Reply with JSON only: {"cards": [{"kind": "ask", "text": "..."}]}, 1 to 3 cards.
    kind:
    - "ask": a sharp follow-up question \(Settings.userName) could ask next, built on what they just said (dig into numbers, pain, timeline, who decides, what they tried).
    - "say": a point worth bringing up now: a relevant example, a benefit tied to the pain they just named, a way to move to next steps.
    - "fact": a specific fact or number from what you know that helps right now. Never invent one.
    - "careful": a risk: a promise, a price, a commitment, a claim the user can't back, or something the other side said that the user missed.
    Rules: each card under 16 words, written as the words the user could say or a crisp cue. Specific to the last minute of talk, never generic advice like "build rapport". Never repeat or reword an earlier card. If the other side just asked the user a question, the first card helps the user answer it. If nothing useful to add, reply {"cards": []}.
    """

    nonisolated static let summaryPrompt = """
    A meeting just ended. You get its transcript from on-device dictation ("Me" is \(Settings.userName), "Them" is everyone else; expect mishearings). Reply with JSON only:
    {"title": "3-7 words: who and what", "summary": "2-3 sentences", "decisions": ["..."], "action_items": [{"task": "verb first", "owner": "\(Settings.userName) or their name", "due": "when, if said, else empty"}], "follow_ups": ["what \(Settings.userName) should send or do to keep this moving"], "open_questions": ["..."]}
    Only what was actually said or clearly agreed. Keep names, numbers and dates exact. Empty lists are fine.
    """

    nonisolated static func parseCards(_ text: String, avoiding earlier: [String] = []) -> [CoachCard] {
        guard let json = MeetingRecord.jsonObject(text) else { return [] }
        let seen = Set(earlier.map { $0.lowercased() })
        return (json["cards"] as? [[String: Any]] ?? []).compactMap { raw in
            guard let text = (raw["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
                  !seen.contains(text.lowercased()) else { return nil }
            return CoachCard(kind: CoachCard.Kind(rawValue: (raw["kind"] as? String ?? "say").lowercased()) ?? .say, text: text)
        }.prefix(3).map { $0 }
    }

    /// The newest earlier meeting whose title or summary shares a name with this one, for context.
    nonisolated static func earlierMeeting(about title: String, in folder: URL?) -> String? {
        let words = title.lowercased().split { !$0.isLetter }.map(String.init).filter { $0.count >= 4 && !["meeting", "call", "with", "sync", "intro"].contains($0) }
        guard !words.isEmpty, let folder,
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return nil }
        for file in files.filter({ $0.pathExtension == "md" }).sorted(by: { $0.lastPathComponent > $1.lastPathComponent }) {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            let head = String(text.components(separatedBy: "## Transcript").first ?? "")
            if words.contains(where: { head.lowercased().contains($0) }) { return String(head.prefix(3000)) }
        }
        return nil
    }

    nonisolated static func ask(model: String, system: String, user: String, maxTokens: Int, effort: String, key: String) async throws -> String {
        let body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "system": system,
            "thinking": ["type": "disabled"],
            "output_config": ["effort": effort],
            "messages": [["role": "user", "content": user]],
        ]
        let reply = try await ClaudeClient.post(body, key: key)
        return (reply["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined()
    }
}

// MARK: - Ears

/// Hands audio buffers from a capture thread to whichever recognition request is current.
private final class SpeechFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?

    func set(_ request: SFSpeechAudioBufferRecognitionRequest?) { lock.lock(); self.request = request; lock.unlock() }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let request = request
        lock.unlock()
        request?.append(buffer)
    }
}

/// One side of the call: speech recognition that turns a pause into a finished line and starts
/// fresh, so an hour-long meeting never hits the recognizer's limits.
@MainActor
final class SpeechLane {
    let speaker: String
    fileprivate let feed = SpeechFeed()
    private let recognizer: SFSpeechRecognizer
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var text = ""
    private var changedAt = Date()
    private var startedAt = Date()
    private var generation = 0
    private var timer: Timer?
    var onLine: ((String) -> Void)?
    var onPartial: ((String) -> Void)?

    init?(speaker: String) {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")) else { return nil }
        self.speaker = speaker
        self.recognizer = recognizer
    }

    func start() {
        begin()
        timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        commit(restart: false)
    }

    private func begin() {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        request.taskHint = .dictation
        request.contextualStrings = ["Jarvis", "Notion", "automation", "CRM"] + Settings.vocabulary
        generation += 1
        let mine = generation
        text = ""
        startedAt = Date()
        changedAt = Date()
        self.request = request
        feed.set(request)
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let words = result?.bestTranscription.formattedString
            let final = result?.isFinal == true || error != nil
            DispatchQueue.main.async {
                guard let self, self.generation == mine else { return }
                if let words, !words.isEmpty, words != self.text {
                    self.text = words
                    self.changedAt = Date()
                    self.onPartial?(words)
                }
                if final { self.commit(restart: self.timer != nil) }
            }
        }
    }

    /// A pause ends the line; so does a long stretch without one.
    private func tick() {
        guard !text.isEmpty else {
            // The recognizer gives up after a long silence; start a fresh one now and then.
            if Date().timeIntervalSince(startedAt) > 50 { commit(restart: true) }
            return
        }
        let still = Date().timeIntervalSince(changedAt)
        if still > 1.3 || Date().timeIntervalSince(startedAt) > 40 { commit(restart: true) }
    }

    private func commit(restart: Bool) {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        generation += 1
        feed.set(nil)
        request?.endAudio()
        task?.cancel()
        (task, request, text) = (nil, nil, "")
        if !line.isEmpty { onLine?(line) }
        guard restart else { return }
        // A recognizer that fails right away would otherwise restart in a tight loop.
        if Date().timeIntervalSince(startedAt) < 1 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, self.timer != nil, self.request == nil else { return }
                self.begin()
            }
        } else {
            begin()
        }
    }
}

/// The Mac's own sound (the other people on the call), through ScreenCaptureKit. Uses the Screen
/// Recording permission Jarvis already has. Jarvis's own sound is left out.
final class SystemAudio: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "local.jarvis.mac.meeting-audio")
    private let onBuffer: @Sendable (AVAudioPCMBuffer) -> Void
    var onStop: (@Sendable (Error) -> Void)?

    init(onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void) { self.onBuffer = onBuffer }

    func start() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else { throw ActionError("No display to capture sound from.") }
        let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 16_000
        config.channelCount = 1
        // Sound only: the smallest, slowest video the stream allows.
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 10, timescale: 1)
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
    }

    func stop() {
        let stream = self.stream
        self.stream = nil
        Task { try? await stream?.stopCapture() }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, let buffer = sample.pcmBuffer else { return }
        onBuffer(buffer)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) { onStop?(error) }
}

private extension CMSampleBuffer {
    var pcmBuffer: AVAudioPCMBuffer? {
        guard let description = CMSampleBufferGetFormatDescription(self),
              let basic = CMAudioFormatDescriptionGetStreamBasicDescription(description),
              let format = AVAudioFormat(streamDescription: basic) else { return nil }
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(self))
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(self, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList)
        return status == noErr ? buffer : nil
    }
}

// MARK: - The session

@MainActor
final class MeetingSession: ObservableObject {
    static let shared = MeetingSession()

    enum Stage: Equatable { case idle, live, wrapping, done(String), failed(String) }

    @Published private(set) var stage = Stage.idle
    @Published private(set) var record: MeetingRecord?
    @Published private(set) var cards: [CoachCard] = []
    @Published private(set) var partials: [String: String] = [:]
    @Published private(set) var thinking = false
    /// Only his mic is heard: the Mac's sound couldn't be captured.
    @Published private(set) var micOnly = false
    @Published private(set) var savedFile: URL?

    var isLive: Bool { stage == .live }
    var onShow: (() -> Void)?
    var onHide: (() -> Void)?

    private var engine: AVAudioEngine?
    private var system: SystemAudio?
    private var lanes: [SpeechLane] = []
    private var wordsAtLastCards = 0
    private var lastCardsAt = Date.distantPast
    private var saveTimer: Timer?
    private var earlier: String?

    /// Starts listening. `title` and `goal` are optional; Jarvis names the meeting at the end.
    func start(title: String? = nil, goal: String? = nil) throws {
        guard !isLive, stage != .wrapping else { return }
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            throw ActionError("Turn on Speech Recognition for Jarvis in System Settings > Privacy & Security.")
        }
        let name = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        record = MeetingRecord(title: name.isEmpty ? "Meeting" : name, goal: goal ?? "", started: Date())
        (cards, partials, savedFile, micOnly) = ([], [:], nil, false)
        (wordsAtLastCards, lastCardsAt) = (0, Date())
        earlier = name.isEmpty ? nil : MeetingCoach.earlierMeeting(about: name, in: MeetingRecord.folder)

        guard let me = SpeechLane(speaker: "Me"), let them = SpeechLane(speaker: "Them") else {
            throw ActionError("Speech recognition isn't available for English on this Mac.")
        }
        for lane in [me, them] {
            lane.onLine = { [weak self, weak lane] text in self?.heard(lane?.speaker ?? "?", text) }
            lane.onPartial = { [weak self, weak lane] text in self?.partials[lane?.speaker ?? "?"] = text }
        }
        lanes = [me, them]

        let engine = AVAudioEngine()
        let input = engine.inputNode
        // Cancels the call's sound coming out of the speakers, so they aren't heard twice.
        try? input.setVoiceProcessingEnabled(true)
        input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
        let feed = me.feed
        // Without a microphone the format is empty, and a tap with that format ends the app.
        guard input.outputFormat(forBus: 0).sampleRate > 0 else { throw ActionError("No microphone found.") }
        input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buffer, _ in feed.append(buffer) }
        try engine.start()
        self.engine = engine
        me.start()

        let theirFeed = them.feed
        let system = SystemAudio { buffer in theirFeed.append(buffer) }
        system.onStop = { [weak self] _ in DispatchQueue.main.async { self?.micOnly = true } }
        self.system = system
        them.start()
        Task {
            do { try await system.start() } catch { micOnly = true }
        }

        stage = .live
        saveTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.save() }
        }
        onShow?()
    }

    /// Stops listening, writes the file, then the summary and action items.
    func stop() {
        guard isLive, var record else { return }
        saveTimer?.invalidate()
        saveTimer = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        system?.stop()
        system = nil
        lanes.forEach { $0.stop() }
        lanes = []
        partials = [:]
        // The last words just landed in self.record.
        record = self.record ?? record
        record.ended = Date()
        self.record = record
        guard save() else {
            stage = .failed("Couldn’t save the transcript. Check file access and free space.")
            return
        }
        guard record.wordCount >= 8 else {
            stage = .done("Nothing much was said, so there's no summary.")
            return
        }
        stage = .wrapping
        Task { await wrapUp() }
    }

    func dismiss() {
        if isLive { return }
        stage = .idle
        onHide?()
    }

    /// New cards now, without waiting for the next pause.
    func nudge() { coach(force: true) }

    private func heard(_ speaker: String, _ text: String) {
        guard var record else { return }
        record.lines.append(.init(speaker: speaker, text: text, at: Date().timeIntervalSince(record.started)))
        self.record = record
        partials[speaker] = nil
        coach(force: false)
    }

    private func coach(force: Bool) {
        guard isLive, let record, let key = Settings.key(for: .claude) else { return }
        let newWords = record.wordCount - wordsAtLastCards
        guard force ? !thinking && newWords > 0 :
            MeetingCoach.shouldCoach(newWords: newWords, sinceLast: Date().timeIntervalSince(lastCardsAt), lastLine: record.lines.last, busy: thinking) else { return }
        thinking = true
        wordsAtLastCards = record.wordCount
        lastCardsAt = Date()
        let earlierCards = cards.prefix(12).map(\.text)
        var context = ""
        if let profile = Settings.profile { context += "WHAT YOU KNOW ABOUT \(Settings.userName.uppercased())\n\(profile.prefix(6000))\n\n" }
        if let earlier { context += "LAST TIME (an earlier meeting on this)\n\(earlier)\n\n" }
        let user = """
        \(context)\(record.heading)
        CARDS YOU ALREADY SHOWED: \(earlierCards.isEmpty ? "none" : earlierCards.joined(separator: " | "))
        TRANSCRIPT, LAST FEW MINUTES:
        \(record.transcript(last: 300))
        """
        Task {
            let reply = try? await MeetingCoach.ask(model: MeetingCoach.liveModel, system: MeetingCoach.livePrompt, user: user,
                                                    maxTokens: 400, effort: "low", key: key)
            thinking = false
            guard isLive else { return }
            let fresh = MeetingCoach.parseCards(reply ?? "", avoiding: Array(earlierCards))
            guard !fresh.isEmpty else { return }
            withAnimation(.timingCurve(0.2, 0, 0, 1, duration: 0.3)) {
                cards.insert(contentsOf: fresh, at: 0)
                if cards.count > 20 { cards.removeLast(cards.count - 20) }
            }
        }
    }

    private func wrapUp() async {
        guard var record, let key = Settings.key(for: .claude) else {
            stage = .failed("No Claude key, so no summary. The transcript is saved.")
            return
        }
        let user = "\(record.heading)\nTRANSCRIPT:\n\(record.transcript().suffix(150_000))"
        let reply = try? await MeetingCoach.ask(model: MeetingCoach.summaryModel, system: MeetingCoach.summaryPrompt, user: user,
                                                maxTokens: 3000, effort: "medium", key: key)
        guard let summary = MeetingRecord.parseSummary(reply ?? "") else {
            stage = .failed("Couldn't write the summary. The transcript is saved.")
            return
        }
        let old = savedFile
        record.summary = summary
        self.record = record
        guard save() else {
            stage = .failed("Couldn’t save the meeting summary. Check file access and free space.")
            return
        }
        // Retain the original until the newly titled summary has actually been written.
        if let old, old != savedFile { try? FileManager.default.removeItem(at: old) }
        let mine: Int
        do { mine = try file(summary) }
        catch {
            stage = .failed("Meeting saved. " + error.localizedDescription)
            return
        }
        stage = .done(mine == 0 ? "Saved. No action items for you." : "Saved. \(mine) action item\(mine == 1 ? "" : "s") on your task sheet.")
    }

    /// Puts the results where he already looks: task sheet, board, notes.
    private func file(_ summary: MeetingRecord.Summary) throws -> Int {
        var count = 0
        for item in summary.actionItems where item.isMine {
            let detail = ["From \(summary.title)", item.due].compactMap { $0 }.joined(separator: ", due ")
            guard JarvisTasks.shared.add(.todo, item.task, state: .waiting, detail: detail) != nil else {
                throw ActionError(JarvisTasks.shared.warning ?? "Could not add a task.")
            }
            count += 1
        }
        let bullets = summary.actionItems.prefix(6).map { "\($0.task) (\($0.owner.isEmpty ? Settings.userName : $0.owner))" }
        Board.shared.add(BoardItem(title: summary.title, content: .card(kind: "info", body: summary.summary, bullets: bullets, stat: nil)))
        var note = summary.summary
        if !summary.decisions.isEmpty { note += "\nDecisions: " + summary.decisions.joined(separator: "; ") }
        if !summary.followUps.isEmpty { note += "\nFollow-ups: " + summary.followUps.joined(separator: "; ") }
        if let savedFile { note += "\nTranscript: \(savedFile.path)" }
        try JarvisNotes.shared.write(title: "Meeting, \(summary.title)", text: note)
        return count
    }

    private func save() -> Bool {
        guard let record, let folder = MeetingRecord.folder else { return false }
        let manager = FileManager.default
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = record.file(in: folder, using: savedFile)
        do {
            try record.markdown().write(to: file, atomically: true, encoding: .utf8)
            try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            savedFile = file
            return true
        } catch {
            ImprovementLog.shared.lesson("Meeting file couldn't be saved: \(error.localizedDescription)")
            return false
        }
    }

    /// Recent meetings whose file has every word of the query, newest first, for the meetings tool.
    nonisolated static func search(_ query: String, limit: Int = 3) -> [(URL, String)] {
        guard let folder = MeetingRecord.folder,
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return [] }
        let words = Knowledge.terms(query)
        return files.filter { $0.pathExtension == "md" }.sorted { $0.lastPathComponent > $1.lastPathComponent }.compactMap { file in
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
            return words.allSatisfy { Knowledge.range(of: $0, in: text) != nil } ? (file, text) : nil
        }.prefix(limit).map { $0 }
    }
}

// MARK: - The window

/// A small dark window at the top right while the meeting runs. Screen sharing can't see it.
@MainActor
final class MeetingWindow {
    private final class Window: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    private var window: Window?

    func show() {
        let window = self.window ?? make()
        self.window = window
        if !window.isVisible {
            let area = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
            window.setFrameOrigin(CGPoint(x: area.maxX - window.frame.width - 16, y: area.maxY - window.frame.height - 12))
        }
        window.alphaValue = 0
        window.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.18; window.animator().alphaValue = 1 }
    }

    func hide() { window?.orderOut(nil) }

    private func make() -> Window {
        let host = NSHostingView(rootView: MeetingView(session: .shared))
        host.sizingOptions = []
        let window = Window(contentRect: CGRect(x: 0, y: 0, width: 340, height: 460),
                            styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
        window.contentView = host
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.level = .floating
        window.isMovableByWindowBackground = true
        window.minSize = CGSize(width: 280, height: 300)
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // Left out of screen sharing and recordings, so the people on the call never see it.
        window.sharingType = .none
        window.setFrameAutosaveName("JarvisMeeting")
        return window
    }
}

private enum Ink {
    static let background = Color(red: 0.086, green: 0.086, blue: 0.094)
    static let surface = Color(red: 0.122, green: 0.122, blue: 0.133)
    static let hairline = Color.white.opacity(0.08)
    static let ink = Color(red: 0.93, green: 0.93, blue: 0.94)
    static let secondary = Color(red: 0.63, green: 0.63, blue: 0.65)
}

struct MeetingView: View {
    @ObservedObject var session: MeetingSession

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            switch session.stage {
            case .live, .idle: live
            case .wrapping: status("Writing the summary and action items…", spinning: true)
            case let .done(message), let .failed(message): finished(message)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Ink.background))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Ink.hairline))
        .foregroundStyle(Ink.ink)
    }

    private var header: some View {
        HStack(spacing: 8) {
            if session.isLive {
                Circle().fill(Brand.flame).frame(width: 7, height: 7)
                if let started = session.record?.started {
                    Text(started, style: .timer).font(.system(size: 12, weight: .medium).monospacedDigit()).foregroundStyle(Ink.secondary)
                }
            }
            Text(session.record?.summary?.title ?? session.record?.title ?? "Meeting").font(.system(size: 13, weight: .semibold)).lineLimit(1)
            Spacer()
            if session.isLive {
                Button { session.nudge() } label: {
                    Image(systemName: session.thinking ? "ellipsis" : "sparkles")
                }
                .buttonStyle(.plain).foregroundStyle(Ink.secondary).help("New ideas now")
                Button("End") { session.stop() }
                    .buttonStyle(.plain).font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Capsule().fill(Brand.flame.opacity(0.9)))
                    .help("End the meeting (Option Shift M)")
            } else {
                Button { session.dismiss() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).foregroundStyle(Ink.secondary)
            }
        }
    }

    private var live: some View {
        VStack(alignment: .leading, spacing: 10) {
            if session.micOnly {
                Text("Only hearing you. Allow Screen Recording for Jarvis to hear the others.")
                    .font(.system(size: 11)).foregroundStyle(Brand.gold)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if session.cards.isEmpty {
                        Text("Listening. Ideas and follow-up questions show up here as the conversation goes.")
                            .font(.system(size: 12)).foregroundStyle(Ink.secondary).padding(.vertical, 6)
                    }
                    ForEach(Array(session.cards.enumerated()), id: \.element.id) { index, card in
                        CoachCardView(card: card).opacity(index < 3 ? 1 : 0.55)
                    }
                }
            }
            .frame(maxHeight: .infinity)
            Divider().overlay(Ink.hairline)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array((session.record?.lines.suffix(4) ?? []).enumerated()), id: \.offset) { _, line in
                    transcriptLine(line.speaker, line.text, dim: false)
                }
                ForEach(session.partials.sorted(by: { $0.key < $1.key }), id: \.key) { pair in
                    transcriptLine(pair.key, pair.value, dim: true)
                }
            }
            .frame(height: 92, alignment: .bottomLeading)
            .clipped()
        }
    }

    private func transcriptLine(_ speaker: String, _ text: String, dim: Bool) -> some View {
        (Text(speaker + "  ").font(.system(size: 10, weight: .semibold)).foregroundColor(speaker == "Me" ? Brand.flame : Ink.secondary)
            + Text(text).font(.system(size: 11)).foregroundColor(dim ? Ink.secondary.opacity(0.7) : Ink.secondary))
            .lineLimit(2)
    }

    private func status(_ text: String, spinning: Bool) -> some View {
        HStack(spacing: 8) {
            if spinning { ProgressView().controlSize(.small) }
            Text(text).font(.system(size: 12)).foregroundStyle(Ink.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func finished(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(message).font(.system(size: 12)).foregroundStyle(Ink.secondary)
            if let summary = session.record?.summary {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(summary.summary).font(.system(size: 12)).lineSpacing(2)
                        if !summary.actionItems.isEmpty {
                            Text("ACTION ITEMS").font(.system(size: 10, weight: .semibold)).foregroundStyle(Ink.secondary)
                            ForEach(Array(summary.actionItems.enumerated()), id: \.offset) { _, item in
                                HStack(alignment: .top, spacing: 6) {
                                    Image(systemName: item.isMine ? "circle" : "person").font(.system(size: 10)).foregroundStyle(item.isMine ? Brand.flame : Ink.secondary)
                                    Text(item.task + (item.isMine ? "" : " · \(item.owner)") + (item.due.map { " · \($0)" } ?? ""))
                                        .font(.system(size: 12))
                                }
                            }
                        }
                        if !summary.followUps.isEmpty {
                            Text("FOLLOW-UPS").font(.system(size: 10, weight: .semibold)).foregroundStyle(Ink.secondary)
                            ForEach(Array(summary.followUps.enumerated()), id: \.offset) { _, text in
                                Text("· " + text).font(.system(size: 12))
                            }
                        }
                    }
                    .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
            if let file = session.savedFile {
                HStack {
                    Button("Open transcript") { NSWorkspace.shared.open(file) }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                }
                .buttonStyle(.plain).font(.system(size: 11, weight: .medium)).foregroundStyle(Brand.flame)
            }
        }
    }
}

private struct CoachCardView: View {
    let card: CoachCard

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: card.symbol).font(.system(size: 12, weight: .medium))
                .foregroundStyle(card.kind == .careful ? Brand.gold : Brand.flame).frame(width: 16)
            VStack(alignment: .leading, spacing: 3) {
                Text(card.label.uppercased()).font(.system(size: 9, weight: .semibold)).foregroundStyle(Ink.secondary)
                Text(card.text).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Ink.surface))
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}
