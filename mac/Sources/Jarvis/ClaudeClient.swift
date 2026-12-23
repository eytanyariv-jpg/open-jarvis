import AVFoundation
import Foundation
import Speech

/// Jarvis's brain on Claude. Claude has no live audio API, so the Mac does the ears and the
/// voice: on-device speech recognition turns each thing the user says into text, the
/// Messages API runs the tool loop with screenshots, and the Mac's own speech voice reads the
/// answer out through the same echo-cancelled player Gemini's audio uses. To the agent it
/// looks like any other live session. Everything, callbacks included, runs on the main queue.
@MainActor
final class ClaudeClient: NSObject, VoiceBackend {
    nonisolated static let model = "claude-opus-5-5"
    nonisolated private static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    nonisolated private static let version = "2026-10-21"
    /// One request can't run forever, and neither can one task.
    private static let maxSteps = 40

    var onEvent: ((LiveEvent) -> Void)?
    /// While on, what the user says is a transcript for them, not a request for Jarvis.
    var transcribing = false
    var onTranscript: ((String) -> Void)?
    var onPartialTranscript: ((String) -> Void)?
    /// Every partial transcript of a spoken request, so the mic can tell a pause from the end.
    var onWords: ((String) -> Void)?

    private var key = ""
    var speaks = true
    private var closed = false
    /// The current turn's conversation. Each new thing the user says starts a fresh one, with
    /// the call so far as text, so screenshots don't pile up and earlier turns are never edited.
    private var messages: [[String: Any]] = []
    private var exchanges: [Exchange] = []
    private var heard = ""
    private var steps = 0
    private var openCalls: [String] = []
    /// The `done` call in the batch now running, and what it says when the batch works.
    private var finishWith: (id: String, say: String)?
    private var busy = false
    private var waiting: [Heard] = []
    /// Words that got neither an action nor an answer, and when. People pause mid-thought, so
    /// they go in again with whatever comes next instead of being forgotten.
    private var unanswered: (words: String, at: Date)?
    private static let sameThought: TimeInterval = 12
    /// What the running turn is about, and the part of it nothing has been done about yet.
    private var turnWords = ""
    private var unacted = ""
    /// Whether the running turn was told that the user has stopped talking.
    private var toldFinal = true
    /// What this turn did, so that "undo that" and "the other one" still mean something later.
    private var did: [String] = []
    /// Whether the user has stopped talking for the turn that is running. Until then
    /// Jarvis acts silently; only a question is spoken mid-sentence.
    private var turnIsFinal = true
    /// What Jarvis would have said after a mid-sentence step, kept for when the user stops.
    private var unspoken: String?
    private var settleTimer: Timer?
    /// How long the words must hold still before Jarvis acts on them mid-sentence.
    private static let settle = 0.7
    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEEE, MMMM d, yyyy, h:mm a zzz"
        return formatter
    }()
    private var latestFrame: Data?
    /// The controls in `latestFrame` with their exact positions, once they have been read.
    private var latestFacts: [String: Any]?
    // Tests put their own in place of these.
    var ask: @Sendable (_ body: [String: Any], _ key: String, _ onText: @escaping @Sendable (String) async -> Void) async throws -> [String: Any] = {
        try await ClaudeClient.stream($0, key: $1, onText: $2)
    }
    var route: @Sendable (String, Mode, String) async -> Router.Decision = { await Router.decide($0, current: $1, key: $2) }
    var recentActivity: () -> String? = { ActivityMemory.shared.recent() }
    /// When he and Jarvis last had anything to do with each other, and whether the running turn came long after it.
    var lastContact = Date()
    private var cold = false
    /// Room talk that would only get words back: said to nobody, so nothing is said.
    private var muted: Bool { cold && !Overheard.isForJarvis(turnWords) && did.allSatisfy { $0.hasPrefix("lookup") } }
    /// What went into a text field this turn.
    private var typed = ""
    /// The tool names behind `openCalls`, and the last hand-off that failed without him knowing.
    private var openNames: [String: String] = [:]
    private var failedJob: String?
    /// Figures that were kept off the voice, for the screen.
    var onPrivate: ((String) -> Void)?
    private var hiddenText = ""
    /// Gets the words instead of the speaker.
    var onVoice: ((String) -> Void)?
    private var request: Task<Void, Never>?
    private var listening: Dictation?
    private var finishing: [Dictation] = []
    private let speaker = Speaker()

    // MARK: VoiceBackend

    func connect(apiKey: String, output: OutputModality, voice: Voice, tools: [[String: Any]], resumeHandle: String?) {
        key = apiKey
        speaks = output == .audio
        if speaks { speaker.warmFillers() }
        // Opens the connection and writes the prompt cache now, so the first request
        // doesn't pay for the handshake or for reading 15K tokens of rules and tools.
        let warm = Self.warmUpBody()
        Task.detached { _ = try? await ClaudeClient.post(warm, key: apiKey) }
        Dictation.prepare { [weak self] problem in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return }
                if let problem { return self.finish(LiveFailure(kind: .needsPermission, detail: problem)) }
                self.onEvent?(.ready)
            }
        }
    }

    func sendAudio(_ pcm16k: Data) {
        if listening == nil {
            // The user talking over the answer cuts it off.
            speaker.stop()
            listening = Dictation(onPartial: { [weak self] dictation, text in
                MainActor.assumeIsolated { self?.partial(text, by: dictation) }
            }, onFinal: { [weak self] dictation, text in
                MainActor.assumeIsolated { self?.dictated(text, by: dictation) }
            })
        }
        listening?.add(pcm16k)
    }

    func endAudioStream() {
        guard let listening else { return }
        listening.finish()
        finishing.append(listening)
        self.listening = nil
    }

    func sendHistory(_ exchanges: [Exchange]) { self.exchanges = Array(exchanges.suffix(Self.remembered)) }

    private static let remembered = 12
    private func remember(_ exchange: Exchange) { exchanges = Array((exchanges + [exchange]).suffix(Self.remembered)) }

    func sendText(_ text: String) { submit(Heard(part: text, full: text, final: true, first: true)) }

    /// Something for Jarvis to know and react to that the user didn't say, like a transcript.
    func sendNote(_ text: String) { submit(Heard(part: text, full: text, final: true, first: true, filler: false)) }

    func sendFrame(_ jpeg: Data) { (latestFrame, latestFacts) = (jpeg, nil) }

    /// What is in the last frame, in words. Saves a look_again before the first click.
    func sendFacts(_ facts: [String: Any]) { latestFacts = facts.isEmpty ? nil : facts }

    func sendToolResponses(_ responses: [ToolResponse]) {
        guard !closed, !openCalls.isEmpty else { return }
        var results: [[String: Any]] = responses.filter { openCalls.contains($0.id) }.map(Self.toolResult)
        // Every tool_use needs its result, or the next request is refused.
        let answered = Set(responses.map(\.id))
        for id in openCalls where !answered.contains(id) {
            results.append(["type": "tool_result", "tool_use_id": id, "content": "Cancelled", "is_error": true])
        }
        for response in responses {
            guard let name = openNames[response.id], Self.handoffs.contains(name) else { continue }
            // Claude not starting stays news when the job then goes to the back office instead.
            if response.body["error"] != nil { failedJob = name } else if failedJob != "start_claude" || name == "start_claude" { failedJob = nil }
        }
        openCalls = []
        openNames = [:]
        let finish = finishWith
        finishWith = nil
        // Every step worked and he added nothing meanwhile, so the batch was the whole task.
        if let finish, !results.contains(where: { $0["is_error"] as? Bool == true }), !waiting.contains(where: \.spoken) {
            ImprovementLog.shared.tool(Toolbox.done, seconds: 0, error: nil)
            let said = finish.say.isEmpty ? Self.answer(in: Self.text(of: messages.last?["content"] as? [[String: Any]] ?? [])) : finish.say
            // Its own words, not the rest of the text that came with the steps.
            // It gets its own budget, so a long status line can't use it up.
            if !finish.say.isEmpty { (spokenCount, streamed, spokenWords, cutOff) = (0, "", 0, false) }
            return finishTurn(said)
        }
        // What he said meanwhile joins the task now, instead of waiting until it's over.
        if let added = takeSpoken() {
            results.append(["type": "text", "text": added.whileWorking])
            turnWords += " " + added.part
            // What answers it may come next to a tool call, so that is said again.
            narrated = false
            owesAnswer = true
            unacted = added.part
            (turnIsFinal, toldFinal) = (added.final, added.final)
            onEvent?(.inputText(added.part + " "))
        }
        messages.append(["role": "user", "content": results])
        send()
    }

    func close() {
        closed = true
        onEvent = nil
        request?.cancel()
        settleTimer?.invalidate()
        listening?.cancel()
        finishing.forEach { $0.cancel() }
        (listening, finishing) = (nil, [])
        speaker.stop()
    }

    // MARK: Turns

    /// What the user said so far, while they are still talking. Once the words hold still for
    /// a moment, the new ones go to Claude, so "open my messages" happens before the sentence ends.
    private func partial(_ text: String, by dictation: Dictation) {
        if transcribing, dictation === listening { onPartialTranscript?(text) }
        if !transcribing, dictation === listening { onWords?(text) }
        if !transcribing, dictation === listening, !closed, let at = Self.nameIndex(in: text, after: dictation.submittedWords) {
            // "Jarvis" stops everything at once; what follows the name is the new request.
            dictation.submittedWords = at + 1
            stopForName()
        }
        guard dictation === listening, !closed, !transcribing, Settings.mode != .brainstorm, Settings.mode != .study else { return }
        settleTimer?.invalidate()
        let settle = stoppedByName ? 1.0 : Settings.mode == .work ? 0.5 : Self.settle
        settleTimer = Timer.scheduledTimer(withTimeInterval: settle, repeats: false) { [weak self, weak dictation] _ in
            MainActor.assumeIsolated {
                guard let self, let dictation, dictation === self.listening, !self.closed else { return }
                let words = Self.words(text)
                guard words.count - dictation.submittedWords >= 2 else { return }
                // Start early only on a clear command ("open my messages"); anything else waits
                // for the end of the sentence, or one sentence becomes several answers.
                let fresh = words.dropFirst(dictation.submittedWords).joined(separator: " ")
                guard Self.startsEarly(fresh), !MicGate.soundsUnfinished(text) else { return }
                let part = words.dropFirst(dictation.submittedWords).joined(separator: " ")
                let first = dictation.submittedWords == 0
                dictation.submittedWords = words.count
                self.submit(Heard(part: part, full: text, final: false, first: first, spoken: true))
            }
        }
    }

    private func dictated(_ text: String, by dictation: Dictation) {
        finishing.removeAll { $0 === dictation }
        guard !closed, !text.isEmpty else { return }
        if transcribing {
            onTranscript?(text)
            return
        }
        let words = Self.words(text)
        let rest = words.dropFirst(dictation.submittedWords).joined(separator: " ")
        let first = dictation.submittedWords == 0
        dictation.submittedWords = words.count
        guard rest.isEmpty else { return submit(Heard(part: rest, full: text, final: true, first: first, spoken: true)) }
        stoppedTalking()
    }

    /// Every word already went in mid-sentence; the user has now stopped.
    func stoppedTalking() {
        if let last = waiting.lastIndex(where: \.spoken) {
            waiting[last].final = true
        } else if busy {
            turnIsFinal = true
            let filler = heldFiller
            heldFiller = (nil, false)
            // Nothing said yet: the work is still going, so let him know he was heard.
            if filler.held, spokenCount == 0, unspoken == nil {
                if let text = filler.text { say(text) } else { speaker.filler(for: Settings.mode) { [weak self] pcm in self?.onEvent?(.audio(pcm)) } }
            }
        } else if !toldFinal, let missed = unanswered {
            // Piece by piece it made no sense. The whole of it might.
            unanswered = nil
            begin(Heard(part: missed.words, full: missed.words, final: true, first: false, spoken: true, missed: true), filler: nil, screen: true)
        } else if let unspoken {
            self.unspoken = nil
            sayReply(unspoken, of: unspoken)
        }
    }

    /// He said "Jarvis": cut the voice and the running request, wait a beat, then listen.
    var onNameHeard: (() -> Void)?
    private var stoppedByName = false

    func stopForName() {
        routing?.cancel()
        stoppedByName = busy
        speaker.stop()
        lastContact = Date()
        request?.cancel()
        request = nil
        settleTimer?.invalidate()
        openCalls = []
        finishWith = nil
        // What he said is dropped. A report that waits its turn isn't, nor is a failure he cut off before hearing it.
        waiting.removeAll(where: \.spoken)
        if busy, spokenText.isEmpty, isFailedReport { failedJob = "ask_jarvis" }
        messages = []
        busy = false
        unspoken = nil
        unanswered = nil
        onEvent?(.interrupted)
        onNameHeard?()
    }

    /// The position of a new "Jarvis" among the words, if he just said it.
    nonisolated static func nameIndex(in text: String, after done: Int) -> Int? {
        let words = Self.words(text)
        guard words.count > done else { return nil }
        return words.indices.dropFirst(done).last { index in
            let word = words[index].lowercased().trimmingCharacters(in: .punctuationCharacters)
            return word == "jarvis" || word == "jarvis's" || word == "jervis"
        }
    }

    /// Whether the newest words, still being spoken, are worth acting on now: an undoable
    /// command up front ("open my messages") and nothing dangling at the end.
    nonisolated static func startsEarly(_ part: String) -> Bool {
        guard !MicGate.soundsUnfinished(part) else { return false }
        let lead = words(part).map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) }
            .drop { politeLead.contains($0) }
        return lead.first.map(commandVerbs.contains) ?? false
    }

    /// Only steps that are easy to undo start early. Sending, texting or calling waits for the
    /// whole sentence, or "text Sam I'll be late… tomorrow" would go out half-written.
    nonisolated static let commandVerbs: Set<String> = [
        "open", "close", "quit", "launch", "play", "pause", "resume", "skip", "go", "search", "find",
        "show", "hide", "read", "start", "stop", "turn", "mute", "unmute", "switch", "scroll",
        "maximize", "minimize", "pull", "bring",
    ]
    nonisolated static let politeLead: Set<String> = ["can", "could", "would", "you", "please", "hey", "jarvis", "ok", "okay", "and", "then", "also", "now"]

    nonisolated static func words(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// Everything he said while Jarvis was busy, as one. Notes keep their own turn.
    private func takeSpoken() -> Heard? {
        let spoken = waiting.filter(\.spoken)
        waiting.removeAll(where: \.spoken)
        return spoken.dropFirst().reduce(spoken.first) { $0?.merged(with: $1) }
    }

    private func submitNext() {
        guard let next = waiting.first else { return }
        submit(next.spoken ? takeSpoken() ?? next : waiting.removeFirst())
    }

    func submit(_ heard: Heard) {
        guard !closed else { return }
        guard !busy else {
            // Words that pile up while Jarvis works go in as one.
            if let last = waiting.last, !last.final, heard.spoken { waiting[waiting.count - 1] = last.merged(with: heard) } else { waiting.append(heard) }
            return
        }
        // A bare "no" or "okay" that answers nothing is noise or his own voice misheard: dropping
        // it here beats the model asking "what's wrong?" (22 of 208 requests in his log).
        if heard.spoken, heard.first, heard.final, waiting.isEmpty, Self.isStrayAck(heard.part, after: exchanges.last) {
            return
        }
        // Asked at once, before the model could act on a guess or let it go.
        if heard.spoken, heard.first, heard.final, let question = Overheard.check(heard.part, after: exchanges) {
            onEvent?(.inputText(heard.part + " "))
            (spokenText, spokenWords, cutOff, turnWords, hiddenText, cold) = ("", 0, false, heard.part, "", false)
            (unanswered, lastContact) = (nil, Date())
            remember(Exchange(heard: heard.part, said: question))
            onEvent?(.outputText(question))
            say(question)
            onEvent?(.turnComplete)
            return submitNext()
        }
        // "Open Slack", "volume up": done on the Mac at once, no model call.
        if heard.first, heard.filler, !transcribing, let quick = onQuickCommand, let call = QuickCommand.parse(heard.part) {
            busy = true
            turnIsFinal = heard.final
            self.heard = heard.part
            onEvent?(.inputText(heard.part + " "))
            quick(call) { [weak self] error in
                guard let self, !self.closed, self.busy, self.heard == heard.part else { return }
                self.busy = false
                if error != nil {
                    // Claude knows more ways to do it; the words are already shown.
                    var retry = heard
                    retry.filler = false
                    return self.begin(retry, filler: nil, screen: true)
                }
                self.lastContact = Date()
                self.remember(Exchange(heard: heard.part, said: "(done on the Mac: \(call.name) \(call.args.values.map { "\($0)" }.sorted().joined(separator: " ")))"))
                self.onEvent?(.turnComplete)
                self.submitNext()
            }
            return
        }
        // Opus starts at once in the current mode while Haiku picks the mode and a filler. Only
        // if Haiku picks another mode, and Opus hasn't acted yet, does Opus start over in it.
        if heard.first, heard.filler, Settings.autoRoute {
            let key = key, mode = Settings.mode, route = route
            let words = [unanswered?.words, heard.part].compactMap { $0 }.joined(separator: " ")
            Speaker.pace = Speaker.pace(mode: mode, studying: false)
            begin(heard, filler: nil, screen: true, fillerNow: false)
            routing?.cancel()
            routing = Task { [weak self] in
                let decision = await route(words, mode, key)
                guard let self, !self.closed, !Task.isCancelled, self.busy, self.heard == heard.part else { return }
                Speaker.pace = Speaker.pace(mode: Settings.mode, studying: decision.study)
                if let new = decision.mode, new != Settings.mode {
                    self.onModeRouted?(new)
                    if self.steps == 1, self.openCalls.isEmpty, self.spokenCount == 0 {
                        self.request?.cancel()
                        // Starting over takes along what the first start had picked up.
                        if !self.before.isEmpty { self.unanswered = (self.before, Date()) }
                        return self.begin(heard, filler: decision.filler, screen: decision.screen)
                    }
                }
                guard self.steps == 1, self.spokenCount == 0, self.openCalls.isEmpty else { return }
                self.sayFiller(heard, decision.filler)
            }
            return
        }
        if heard.first { Speaker.pace = Speaker.pace(mode: Settings.mode, studying: false) }
        begin(heard, filler: nil, screen: true)
    }

    /// Runs a quick command on the Mac and calls back with an error, or nil when it worked.
    var onQuickCommand: (@MainActor (ToolCall, @escaping @MainActor (String?) -> Void) -> Void)?

    /// The mode Haiku picked for a request; the agent switches to it before Opus starts.
    var onModeRouted: ((Mode) -> Void)?

    private var routing: Task<Void, Never>?

    /// A quick "On it" so the user knows they were heard, before any real work.
    /// Jarvis acts while he is still talking, but answers only once he stops: a filler picked
    /// mid-sentence waits here until then.
    private var heldFiller: (text: String?, held: Bool) = (nil, false)

    private func sayFiller(_ heard: Heard, _ filler: String?) {
        guard heard.first, heard.filler, speaks, Self.words(heard.part).count >= 3, !cold || Overheard.isForJarvis(heard.part) else { return }
        guard heard.final || turnIsFinal else { heldFiller = (filler, true); return }
        if let filler { say(filler) } else { speaker.filler(for: Settings.mode) { [weak self] pcm in self?.onEvent?(.audio(pcm)) } }
    }

    /// What he said just before the running turn that nothing had been done about.
    private var before = ""

    private func begin(_ heard: Heard, filler: String?, screen: Bool, fillerNow: Bool = true) {
        heldFiller = (nil, false)
        (spokenText, handedOff, owesAnswer, silenced, hiddenText) = ("", false, false, "", "")
        typed = ""
        let gap = Date().timeIntervalSince(lastContact)
        // A question of his own that is still open can be answered a while later.
        let open = exchanges.last?.said.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") == true && gap < 300
        cold = heard.spoken && !stoppedByName && !open && gap > Overheard.warm
        if fillerNow { sayFiller(heard, filler) }
        busy = true
        turnIsFinal = heard.final
        // Written mid-sentence and overtaken by more words: he never heard it, so it wasn't asked,
        // and the first half goes along with the rest.
        if speaks, heard.spoken, let unspoken, let last = exchanges.last, last.said == unspoken, last.did.isEmpty {
            exchanges.removeLast()
            unanswered = (last.heard, Date())
        }
        unspoken = nil
        self.heard = heard.part
        steps = 0
        did = []
        before = ""
        narrated = false
        if heard.spoken, let earlier = unanswered {
            if Date().timeIntervalSince(earlier.at) < Self.sameThought { before = earlier.words } else { remember(Exchange(heard: earlier.words, said: "")) }
            unanswered = nil
        }
        turnWords = before.isEmpty ? heard.part : before + " " + heard.part
        unacted = heard.spoken ? turnWords : ""
        toldFinal = heard.final
        if heard.filler, !heard.missed { onEvent?(.inputText(heard.part + " ")) }
        var content: [[String: Any]] = [["type": "text", "text": "Now: \(Self.clock.string(from: Date()))"]]
        if heard.first, let recent = recentActivity() {
            content.append(["type": "text", "text": "What they've been doing on this Mac lately (app | window, from activity memory):\n\(recent)"])
        }
        if !exchanges.isEmpty {
            let earlier = exchanges.map { "User: \($0.heard)\nYou: \($0.said.isEmpty ? "(silent)" : $0.said)" + ($0.did.isEmpty ? "" : "\nYour actions: \($0.did)") }.joined(separator: "\n")
            content.append(["type": "text", "text": "Earlier in this call:\n\(earlier)"])
        }
        if screen, let latestFrame {
            content.append(["type": "text", "text": "The screen right now:"])
            content.append(Self.image(latestFrame))
            if let latestFacts, let data = try? JSONSerialization.data(withJSONObject: ["screen": latestFacts], options: [.sortedKeys]) {
                content.append(["type": "text", "text": String(decoding: data, as: UTF8.self)])
            }
        }
        if cold { content.append(["type": "text", "text": Overheard.note(minutes: max(1, Int(gap / 60)), working: Settings.mode == .work)]) }
        if stoppedByName {
            stoppedByName = false
            content.append(["type": "text", "text": "They just stopped you by saying your name. Drop what you were saying or doing; respond only to what they say now."])
        }
        if !before.isEmpty {
            content.append(["type": "text", "text": "Moments ago they said this, and nothing has been done about it: \"\(before)\". If it is the start of what they say now, take them as one request. Both may also be talk that wasn't meant for you: then reply with an empty message, don't ask."])
        }
        content.append(["type": "text", "text": heard.message])
        messages = [["role": "user", "content": content]]
        send()
    }

    private func send() {
        steps += 1
        spokenWords = 0
        cutOff = false
        guard steps <= Self.maxSteps else { return finishTurn("That took too many steps, so I stopped.") }
        let body = Self.body(messages: messages)
        stepStarted = Date()
        let key = key, ask = ask
        let hear: @Sendable (String) async -> Void = { [weak self] text in await self?.streamedText(text) }
        streamed = ""
        spokenCount = 0
        saidInStep = false
        request = Task { [weak self] in
            do {
                let reply: [String: Any]
                do {
                    reply = try await ask(body, key, hear)
                } catch let error where !(error is LiveFailure) && !(error is CancellationError) {
                    // Stopped on purpose, which URLSession reports as a network error of its own.
                    try Task.checkCancellation()
                    // A stream that breaks before it says anything gets one plain try.
                    guard self?.spokenCount == 0 else { throw error }
                    reply = try await Self.post(body, key: key)
                }
                guard let self, !self.closed, !Task.isCancelled else { return }
                self.handle(reply)
            } catch {
                // A request that was stopped has nothing to say about the call, which goes on.
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                self?.finish(error as? LiveFailure ?? LiveFailure(kind: .network, detail: ""))
            }
        }
    }

    /// When the running model call went out, for the timing in the improvement log.
    private var stepStarted = Date()

    /// The reply so far, as it streams in, and how much of it is already spoken.
    private var streamed = ""
    private var spokenCount = 0
    /// This step's text was heard, not just left out as thinking out loud.
    private var saidInStep = false
    /// He spoke while this task ran, so the next thing said may answer him.
    private var owesAnswer = false
    /// The last text that wasn't said because it came with a quick step.
    private var silenced = ""

    /// Speaks whole sentences while the rest is still being written, so long answers start sooner.
    /// Only once he has stopped talking; Work mode's rules keep it quiet while he dictates.
    private func streamedText(_ text: String) {
        guard !closed, busy else { return }
        streamed += text
        guard speaks, turnIsFinal else { return }
        let rest = streamed.dropFirst(spokenCount)
        guard let end = Self.sentenceEnd(in: rest) else { return }
        // finishTurn decides whether these are said at all, and it can't take back spoken words.
        if did.allSatisfy({ $0.hasPrefix("lookup") }) && (heardJustAStart || Self.isHoldingReply(streamed)) { return }
        if muted { return }
        // One spoken status line per request; later ones wait, and only the final answer is said.
        if narrated { return }
        // Text next to a quick step isn't said, and only the end of the reply tells which it is.
        // Short text waits for that, a moment at most; anything longer is an answer.
        if !saidInStep, Self.words(streamed).count <= Self.longestStatus { return }
        // A short sentence comes along with the next one, so each is looked at by itself.
        let sentence = Self.sentences(String(rest[..<end])).filter { !Self.isNarration($0) && !Self.isEcho($0, of: typed) }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        spokenCount += rest.distance(from: rest.startIndex, to: end)
        if !sentence.isEmpty {
            saidInStep = true
            say(sentence)
        }
    }

    /// Where the last finished sentence in the text ends, once there is enough to be worth saying.
    nonisolated static func sentenceEnd(in text: Substring, minimum: Int = 24) -> Substring.Index? {
        var end: Substring.Index?
        var i = text.startIndex
        while i < text.endIndex {
            let next = text.index(after: i)
            // A line break ends a text block (Jarvis is about to act), so whatever came before is said now.
            if text[i] == "\n", text[..<i].contains(where: { !$0.isWhitespace }) {
                end = next
            } else if ".!?".contains(text[i]), next < text.endIndex, text[next].isWhitespace, text.distance(from: text.startIndex, to: next) >= minimum {
                end = next
            }
            i = next
        }
        return end
    }

    nonisolated static func asksWhatIsUrgent(_ text: String) -> Bool {
        let lower = text.lowercased()
        func has(_ pattern: String) -> Bool { lower.range(of: pattern, options: .regularExpression) != nil }
        return has(#"\b(anything|something) (else )?(urgent|important|on fire|i need|before (i|bed))\b|\bbefore (i (sleep|go to (sleep|bed)|crash)|bed)\b"#) && !has(#"\b(calendar|schedule|meetings?|tomorrow|agenda|events?|appointments?)\b|^back office"#)
    }

    private func handle(_ reply: [String: Any]) {
        let content = reply["content"] as? [[String: Any]] ?? []
        if let usage = reply["usage"] as? [String: Any] { ImprovementLog.shared.model(usage, seconds: Date().timeIntervalSince(stepStarted), step: steps) }
        // Sent back exactly as it came, thinking blocks included.
        messages.append(["role": "assistant", "content": content])
        switch reply["stop_reason"] as? String {
        case "tool_use":
            let calls = content.filter { $0["type"] as? String == "tool_use" }.compactMap { block -> ToolCall? in
                guard let id = block["id"] as? String, let name = block["name"] as? String else { return nil }
                var args = block["input"] as? [String: Any] ?? [:]
                // "Anything urgent before I sleep?" got his whole next day read out. Told not to, the
                // model still did, so for that question the calendar only holds what is early.
                if name == "calendar", Self.asksWhatIsUrgent(turnWords) { args["early_only"] = true }
                return ToolCall(id: id, name: name, args: args)
            }
            openCalls = calls.map(\.id)
            openNames = Dictionary(calls.map { ($0.id, $0.name) }, uniquingKeysWith: { $1 })
            finishWith = calls.last { $0.name == Toolbox.done }.map { (id: $0.id, say: $0.args["say"] as? String ?? "") }
            typed += calls.filter { ["type", "set_text", "app_keys"].contains($0.name) }.compactMap { $0.args["text"] as? String }.map { " " + $0 }.joined()
            did += calls.filter { $0.name != Toolbox.done }.map(Self.summary)
            if calls.contains(where: { Self.handoffs.contains($0.name) }) { handedOff = true }
            // Looking isn't doing.
            if calls.contains(where: { !["look_again", "wait", "lookup"].contains($0.name) }) { unacted = "" }
            guard !calls.isEmpty else { return finishTurn(Self.text(of: content)) }
            // A timer's confirmation has to come from what was set, not from words written before it.
            if let finish = finishWith, calls.contains(where: { $0.name == Toolbox.setTimer }) {
                finishWith = nil
                silenced = finish.say
            }
            sayStatus(Self.text(of: content), worthSaying: calls.contains { ($0.name != "start_claude" && Self.handoffs.contains($0.name)) || $0.name == Toolbox.endCall })
            onEvent?(.toolCalls(calls))
        case "refusal":
            finishTurn("I can't help with that one.")
        case "pause_turn":
            send()
        default:
            finishTurn(Self.text(of: content))
        }
    }

    private static let longestStatus = 25

    /// Text that came with tool calls. He hears it when a job is handed off, as a goodbye, when the
    /// task runs long or when he asked something meanwhile; next to a quick step it would only narrate.
    /// "Starting Claude on it" waits for the result: the start can fail.
    private func sayStatus(_ text: String, worthSaying: Bool) {
        if speaks, !saidInStep, !narrated, turnIsFinal, !muted, worthSaying || steps > 3 || owesAnswer {
            let status = Self.sentences(text).filter { !Self.isNarration($0) && !Self.isRetry($0) }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
            if !status.isEmpty {
                saidInStep = true
                // A done in the same batch finishes with this text: it isn't said twice.
                streamed = text
                spokenCount = text.count
                say(status)
            }
        }
        if saidInStep { (narrated, owesAnswer) = (true, false) } else if !Self.answer(in: text).isEmpty { silenced = Self.answer(in: text) }
    }

    /// "The page didn't load, so I'll try again." beside a tool call: he only needs to know if the
    /// last try fails too, and that goes in the last reply, which this never touches.
    nonisolated static func isRetry(_ sentence: String) -> Bool {
        let text = sentence.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        return !text.hasSuffix("?") && text.range(of: #"^(the |his |their )?(\w+ )?(page|screen|script|search|site|tab|window|browser|forecast|chrome|safari|it)\b.*(n't|\bnot\b|\bstill\b|\bnothing\b)|\btry(ing)? (again|once more|another|a different|opening|loading|that again|it again)\b"#, options: .regularExpression) != nil
    }

    /// What in text beside quick steps could be an answer: not thinking out loud, nor "I'll open his email".
    nonisolated static func answer(in text: String) -> String {
        sentences(text).filter { !isNarration($0) && !announcesWork($0) }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// "Nothing new there." to a second back office report in the same call. After the first one it
    /// may be the answer, so then it is said.
    private func toldAgain(_ reply: String) -> Bool {
        turnWords.hasPrefix("BACK OFFICE (completed)") && exchanges.contains { $0.heard.hasPrefix("BACK OFFICE") && !$0.said.isEmpty } && Self.saysNothingNew(reply)
    }

    nonisolated static func saysNothingNew(_ reply: String) -> Bool {
        let text = reply.replacingOccurrences(of: "\u{2019}", with: "'")
        guard sentences(text).count == 1, text.range(of: #"\d|\?|\b(but|except|though|apart|only|now)\b"#, options: [.regularExpression, .caseInsensitive]) == nil else { return false }
        return text.range(of: #"\b(i('ve)? (already|just) told you|you('ve| have)? (already|just) heard)\b|^\s*(there's )?nothing new( there| here| on that( one)?| to add)?\W*$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// He said only the start of something, and it doesn't answer a question of Jarvis's.
    private var heardJustAStart: Bool {
        guard !unacted.isEmpty, MicGate.soundsUnfinished(unacted) else { return false }
        return exchanges.last?.said.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") != true
    }

    nonisolated static func isJustTheName(_ text: String) -> Bool {
        let said = words(text).map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) }.filter { !$0.isEmpty }
        return said.contains(WakeListener.name.lowercased()) && said.allSatisfy { [WakeListener.name.lowercased(), "hey", "hi", "hello", "ok", "okay", "yo"].contains($0) }
    }

    private func finishTurn(_ reply: String) {
        // It answered next to its last step and has nothing to add: then that was the answer.
        let written = reply.withoutWrittenSilence
        var reply = written.isEmpty && !narrated ? silenced : written
        // Called by name, he always gets an answer, whatever the rules on silence made of it.
        if reply.isEmpty, did.isEmpty, turnIsFinal, Self.isJustTheName(turnWords) { reply = "Yes?" }
        // Looking up a name he just said doesn't make it his turn to be asked about it.
        let onlyLooked = did.allSatisfy { $0.hasPrefix("lookup") }
        // "Still catching the rest" is never worth saying: silence keeps the words for what he says next.
        // Nor is "Tell him what?" while he is still on his way there.
        var said = muted ? "" : (onlyLooked && Self.isHoldingReply(reply)) || (onlyLooked && heardJustAStart && (reply.contains("?") || reply.contains("the rest"))) ? ""
            : toldAgain(reply) ? "" : Self.justTheChoice(in: Self.withoutNarration(reply), asked: turnWords, acted: !onlyLooked || Settings.mode == .study, lookedUp: !did.isEmpty)
        // Streamed in one go with more words, or over the limit of the quick check: still asked.
        if said.isEmpty, did.isEmpty, turnIsFinal, let question = Overheard.check(turnWords, after: exchanges) { said = question }
        // He watched the words appear: reading them back to him is noise.
        if !typed.isEmpty { said = Self.sentences(said).filter { !Self.isEcho($0, of: typed) }.joined().trimmingCharacters(in: .whitespacesAndNewlines) }
        var failure: String?
        if let job = failedJob ?? (isFailedReport ? "ask_jarvis" : nil), !FailedJob.isMentioned(in: said, for: job) {
            let line = FailedJob.line(for: job)
            (failure, said) = (line, said.isEmpty ? line : line + " " + said)
        }
        if said.isEmpty, !unacted.isEmpty {
            if turnIsFinal, !toldFinal, waiting.isEmpty { return askAgain() }
            unanswered = (Self.words(unacted).suffix(120).joined(separator: " "), Date())
        }
        if unanswered == nil || !did.isEmpty { remember(Exchange(heard: turnWords, said: said, did: did.suffix(10).joined(separator: "; "))) }
        failedJob = nil
        if !said.isEmpty || !did.isEmpty { lastContact = Date() }
        // What streaming already said isn't said twice.
        var rest = spokenCount > 0 ? String(streamed.dropFirst(spokenCount)).trimmingCharacters(in: .whitespacesAndNewlines) : said
        if spokenCount > 0, let failure { rest = rest.isEmpty ? failure : failure + " " + rest }
        spokenCount = 0
        streamed = ""
        if !said.isEmpty {
            onEvent?(.outputText(said))
            // Mid-sentence, even a question waits until he stops talking.
            if turnIsFinal { sayReply(rest, of: said) } else { unspoken = said }
        }
        // Mid-sentence with nothing done yet, the request isn't over.
        if turnIsFinal || unanswered == nil || !did.isEmpty { onEvent?(.turnComplete) }
        busy = false
        messages = []
        submitNext()
    }

    /// "Two Sams on screen, so I need to check. Sam Lee or Sam Park?": he only needs the
    /// question. When nothing was done yet and the reply ends by asking him to pick, the sentences
    /// before it go if they are about that same choice. A number, a problem, or an answer to a
    /// question of his is news, so then the whole reply stays.
    nonisolated static func justTheChoice(in reply: String, asked: String, acted: Bool, lookedUp: Bool = false) -> String {
        var parts = sentences(reply).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard !acted, var question = parts.popLast(), question.hasSuffix("?") else { return reply }
        // "Two Sams here, so which one: Sam Lee or Sam Park?"
        if let cut = question.range(of: ": ", options: .backwards) ?? (question.range(of: #"^(Two|Three|Both|There are)\b"#, options: .regularExpression) == nil ? nil : question.range(of: ", ")),
           question[cut.upperBound...].range(of: #"^\p{Lu}.* or .*\p{Lu}"#, options: .regularExpression) != nil {
            let lead = String(question[..<cut.lowerBound])
            if lead.range(of: #"^(So )?[Ww]hich( one)?$"#, options: .regularExpression) == nil { parts.append(lead) }
            question = String(question[cut.upperBound...])
        }
        let lower = question.lowercased()
        let picks = lower.range(of: #"^(which|who|who's|whose|where|do you mean|did you mean)\b"#, options: .regularExpression) != nil
            || question.range(of: #"^\p{Lu}[\w' ]* or (your |his |their )?[^,]*\p{Lu}[^,]*\?$"#, options: .regularExpression) != nil
        guard picks, !lower.contains("you think"), !isQuestion(asked) else { return reply }
        let subject = Set(contentWords(question).map(stem))
        for part in parts {
            let text = part.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            // "Lookup found no Sam, but his sister is Sam, so I need to ask which one.": that is the question again.
            if text.range(of: #"^[^\d?]*\bso i('ll| need to| have to| should) (ask|check|confirm)\b[^,;:]*\b(which|who)\b[^,;:]*$"#, options: .regularExpression) != nil, text.range(of: #"n't\b|\bnot\b|\bfailed\b|\balready\b"#, options: .regularExpression) == nil { continue }
            if part.hasSuffix("?") || text.contains(where: \.isNumber) || text.range(of: #"n't\b|\bnot\b|\bno\b|\bfailed\b|\balready\b"#, options: .regularExpression) != nil { return reply }
            if subject.isDisjoint(with: contentWords(part).map(stem)) { return reply }
            // What a lookup found can be news; that there are two of them isn't.
            if lookedUp, text.range(of: #"\b(two|both|screen|messages|contacts|match|which)\b"#, options: .regularExpression) == nil { return reply }
        }
        return question
    }

    /// "Sams" and "Sam" are the same word here.
    private nonisolated static func stem(_ word: String) -> String { word.count > 3 && word.hasSuffix("s") ? String(word.dropLast()) : word }

    /// He asked something, so what comes before a question back may be the answer.
    nonisolated static func isQuestion(_ words: String) -> Bool {
        words.contains("?") || words.lowercased().range(of: #"(^|\b(jarvis|and|also|then|so|hey|ok|okay) )(what|what's|who|who's|when|when's|where|where's|why|how|how's|which|is|are|was|were|do|does|did|has|have|any)\b"#, options: .regularExpression) != nil
    }

    private nonisolated static let acks: Set<String> = [
        "no", "nope", "nah", "yes", "yeah", "yep", "yup", "ok", "okay", "alright", "all right", "right",
        "sure", "hmm", "hm", "mm", "uh", "um", "huh", "oh", "cool", "fine", "got it", "thanks", "thank you",
    ]

    /// A lone yes, no or okay when Jarvis didn't just ask anything.
    /// After an action it may mean "undo that", so it goes through then.
    nonisolated static func isStrayAck(_ words: String, after last: Exchange?) -> Bool {
        let bare = words.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        guard acks.contains(bare) else { return false }
        guard let last else { return true }
        return !last.said.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") && last.did.isEmpty
    }

    /// A reply that only says Jarvis is waiting for the rest of the sentence.
    nonisolated static func isHoldingReply(_ text: String) -> Bool {
        let t = text.lowercased()
        guard !t.isEmpty else { return false }
        // A stray symbol or dash instead of an empty reply.
        if !t.contains(where: { $0.isLetter || $0.isNumber }) { return true }
        // "(empty)", "[silence]": what it was told to do, written out.
        if t.range(of: #"^\W*(empty|silent|silence|no|stays? silent)?\W*(reply|message|response)?\W*$"#, options: .regularExpression) != nil, "([*".contains(t.first!) { return true }
        guard t.count < 90 else { return false }
        // "Side talk, not for me.": the reason for a silence, said aloud.
        if t.range(of: #"^\W*side talk\b[^?]*$"#, options: .regularExpression) != nil { return true }
        if !t.contains("?"), t.range(of: #"\b(hold|holding|wait|waiting)\b.*\b(rest of|the rest|full request|full sentence|whole sentence|you finish)\b"#, options: .regularExpression) != nil { return true }
        return ["the rest of the sentence", "still talking, so", "stay quiet until", "this is a fragment", "it's a fragment", "so i'm holding", "holding off until", "hold until the rest", "the rest of that", "the rest of it", "for the rest", "on the rest", "still catching", "still listening",
                "i'm listening", "finish your thought", "nothing's clear yet", "nothing is clear yet", "keep going",
                "go ahead, i'm", "waiting for you to finish", "mid-sentence", "staying quiet", "staying silent", "say nothing yet", "saying nothing yet"]
            .contains { t.contains($0) }
    }

    /// He stopped talking while Jarvis was deciding that a piece of the sentence meant nothing yet.
    /// The same turn goes on, now knowing that this was all of it.
    private func askAgain() {
        toldFinal = true
        messages.removeLast()
        guard var last = messages.popLast(), var content = last["content"] as? [[String: Any]] else { return }
        content.append(["type": "text", "text": Heard.missed(unacted)])
        last["content"] = content
        messages.append(last)
        send()
    }

    /// One tool call in a few words.
    nonisolated static func summary(_ call: ToolCall) -> String {
        let words = call.args.sorted { $0.key < $1.key }.compactMap { $0.value as? String }.joined(separator: " ")
        return words.isEmpty ? call.name : "\(call.name) \(words.prefix(60))"
    }

    /// Words spoken in this model step, and whether a sentence was already dropped. Asking for
    /// short replies barely moved the length (13 of 71 eval replies ran past 40 words), so the
    /// voice stops at a budget instead; the caption keeps the full text. Per step, so a status
    /// line before a tool call never eats the final answer's budget.
    private var spokenWords = 0
    private var cutOff = false
    /// A status line next to a tool call was already spoken this request.
    private var narrated = false
    /// Everything said aloud this request, filler included.
    private var spokenText = ""
    /// A job went to the back office or a coding agent; its answer comes later, on its own.
    private var handedOff = false
    nonisolated static let handoffs: Set<String> = ["ask_jarvis", "start_claude", "message_thread"]

    /// What of a finished reply is still worth saying. Only a sentence that announces work again is
    /// dropped ("I'm checking Marcus's reply now."): after a handoff that was already announced,
    /// otherwise when it shares its words with what was said. Sharing words isn't enough by itself, or "Klaus isn't free
    /// Thursday" would go missing after "Checking if Klaus is free Thursday".
    nonisolated static func unsaid(_ reply: String, after spoken: String, handedOff: Bool) -> String {
        let said = contentWords(spoken)
        let announced = handedOff && clauses(spoken).contains(where: isAnnouncement)
        func isOld(_ part: String) -> Bool {
            let words = contentWords(part)
            return announced || Double(words.intersection(said).count) >= 0.6 * Double(words.count)
        }
        return sentences(reply).filter { sentence in
            let trimmed = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || restates(trimmed, spoken) { return false }
            guard !spoken.isEmpty, announcesWork(trimmed) else { return true }
            return !isOld(trimmed)
        }.map { sentence in
            // "Reminder's set for four, and I'm checking Marcus's reply now": only the first half is news.
            guard !spoken.isEmpty, let cut = sentence.range(of: ", and ", options: .backwards), !sentence.contains("?") else { return sentence }
            let first = String(sentence[..<cut.lowerBound]), second = String(sentence[cut.upperBound...])
            if announcesWork(second), isOld(second) { return first + "." }
            let start = first.trimmingCharacters(in: .whitespaces)
            if announcesWork(start), isOld(start) { return (first.first == " " ? " " : "") + second.prefix(1).uppercased() + second.dropFirst() }
            return sentence
        }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// "Canberra's the capital." and then "Canberra is the capital.": every word, in the same order,
    /// is in one sentence he already heard. Not when that one was only about checking ("Let me see
    /// if Marcus replied."), because then this is the answer.
    nonisolated static func restates(_ sentence: String, _ spoken: String) -> Bool {
        func bare(_ text: String) -> [String] {
            words(text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")).map {
                let word = $0.trimmingCharacters(in: .punctuationCharacters)
                return word.hasSuffix("'s") ? String(word.dropLast(2)) : word
            }.filter { !$0.isEmpty && !fillerWords.contains($0) }
        }
        let new = bare(sentence)
        guard new.count >= 2, !sentence.hasSuffix("?") else { return false }
        return sentences(spoken).contains { old in
            let text = old.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.hasSuffix("?"), text.range(of: #"^(\w+ing|let|i'll|i'm|i will|i am|going|on it|right)\b|\b(if|whether|will|should|would|could|may|might)\b"#, options: .regularExpression) == nil else { return false }
            var left = new[...]
            for word in bare(old) where word == left.first { left = left.dropFirst() }
            return left.isEmpty
        }
    }

    /// Every part of the sentence only says that work is under way or that word will follow. Anything
    /// with a number, a "not" or a question in it is news.
    nonisolated static func announcesWork(_ sentence: String) -> Bool {
        let text = sentence.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        guard !text.contains(where: { $0.isNumber || $0 == "?" }), !text.contains("n't"), !text.contains(" not ") else { return false }
        let parts = clauses(text)
        return !parts.isEmpty && parts.allSatisfy(isAnnouncement)
    }

    private nonisolated static func clauses(_ text: String) -> [String] {
        text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: #"(, and |, then |, so |, but |; |, |(?<=[.!?])\s+)"#, with: "\n", options: .regularExpression)
            .split(separator: "\n").map(String.init)
    }

    private nonisolated static func isAnnouncement(_ clause: String) -> Bool {
        clause.range(of: announcement, options: .regularExpression) != nil
    }

    private nonisolated static let announcement = #"^\s*((on it|right|right then|okay|ok|sure|will do|one moment|back shortly|leave it with me)[.! ]*$|((i'm|i am|(the )?back office is) )?((now|just|still) )?(checking|pulling|looking (at|into|for|up)|asking|getting|digging|handing|fetching|finding|searching|gathering|compiling|passing)\b|(i'll|i will|let me|the back office will) ((just|now) )?(tell|text|let|get|dig|check|pull|ask|have|come back|be back|report|look|hand|find|update|shout|pass|fetch|gather|(give|send) (you|the gist))\b|(i'll be )?back in a (moment|minute|sec|second|bit)\b|(will )?(text|send) (it|them|that) (all )?(over|to you|to your)\b)"#

    /// The prompt says not to think out loud, and the evals show it does anyway ("Let me look him
    /// up.", "I'll run it through the calculator."), so those sentences are never said or sent.
    /// If nothing else is left, the reply stays as it was: an odd line beats silence.
    nonisolated static func withoutNarration(_ reply: String) -> String {
        // A prompt heading read out ("WHO FIRST: Sam Lee or Sam Park?") loses the heading.
        let reply = reply.replacingOccurrences(of: #"\b(WHO FIRST|BACK OFFICE|GUARDRAILS|DOING TASKS)\s*[:.-]\s*"#, with: "", options: .regularExpression)
        let kept = sentences(reply).filter { !isNarration($0) }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        // Explaining that it typed his words is worth less than silence: he sees them appear.
        if kept.isEmpty, sentences(reply).allSatisfy(isDictationTalk) { return "" }
        return kept.isEmpty ? reply : kept
    }

    nonisolated static func isEcho(_ sentence: String, of typed: String) -> Bool {
        func plain(_ text: String) -> [String] { text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        let said = plain(sentence), written = Set(plain(typed))
        guard !said.isEmpty, !written.isEmpty, !sentence.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") else { return false }
        return Double(said.filter(written.contains).count) >= 0.9 * Double(said.count)
    }

    /// "Work mode, text field focused, so I'll type it in.": how it took his words, never for him.
    nonisolated static func isDictationTalk(_ sentence: String) -> Bool {
        let lower = sentence.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        return !lower.hasSuffix("?") && dictationTalk.contains { lower.range(of: $0, options: .regularExpression) != nil }
    }

    private nonisolated static let dictationTalk = [
        #"\b(reads?|looks?|sounds?) (as|like) dictation\b|\b(this|that|it)( is|'s)( clearly| all| just)? dictation\b|^dictation\b"#,
        #"^work mode\b"#,
        #"\bfocused\b.*\b(i('ll| will|'m)( just)? (type|typing)|typing)\b|\bfocused\b.*\bso (this|that|it)('s| is)\b"#,
        #"^i('ll| will|'m going to)( just)? type (it|that|this|them|the (message|text|dictation|words))\b"#,
        #"^typing (it|that|this|the (message|text|dictation|words))\b"#,
        #"\b(text|message|input) (field|box|area) (is )?focused\W*$|\bstays unsent until\b"#,
    ]

    nonisolated static func isNarration(_ sentence: String) -> Bool {
        let text = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.range(of: #"\b(WHO FIRST|BACK OFFICE|GUARDRAILS|DOING TASKS|USER_SAID)\b"#, options: .regularExpression) != nil { return true }
        let lower = text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        if isDictationTalk(text) { return true }
        // A promise to him ("I'll text you when it's back") or a question is for him, not narration.
        if lower.hasSuffix("?") || lower.range(of: #"\byou\b"#, options: .regularExpression) != nil || lower.range(of: aPlan, options: .regularExpression) != nil { return false }
        return narration.contains { lower.range(of: $0, options: .regularExpression) != nil }
    }

    /// Kept narrow on purpose: a line that also carries news ("The search came back empty.") must get through.
    private nonisolated static let narration = [
        #"^(let me|i'll|i will|i need to|i'm going to|i should|first,? i'll|i'll first)( just| first| quickly)? (look (at|up|for|him|her|them|it|that|this)|check (the|his|her|their|what|that|if|it)|open (the|it|his|her|their|\w+'s)|click|scroll|read (the|it)|verify|work out|see (the thread|what)|run (it|that|this) through|ask which|confirm which)\b[^,;:]*$"#,
        #"\b(via|through|using) (applescript|the calculator|app_elements|set_text|press_element|ask_jarvis|the background route)\b[^,;:]*$"#,
        #"^the user('s earlier| asks| is asking| wants (me to|(the|that|this|his|their) (typed |last )?(text|message|draft|field|line|words))\b.*)\b"#,
        #"\bis (hebrew|spanish|french|arabic) for\b.*, so i('ll|'m)\b"#,
        #"^\w+ing that means (clearing|deleting|undoing|removing)\b"#,
        #"^two (sams|contacts|people) (here|are possible|(could|might) (match|mean))\b"#,
        #"\bmy last (retype|click)\b"#,
        #"^the user wants (me )?to\b.*\bso i'll\b|^the (screen|script) (hasn't|still|isn't|returned nothing)\b.*, so i'll\b|^i can't read (the|this|his|her|their) [^.]* from here, so i'll\b|^tell the back office to\b[^?]*$"#,
        #"^(so )?i('ll| will| need to| should|'d better) (ask|check)( him| them| you)?( first| which( one)?)?\W*$"#,
        #"^(scratching|clearing) (that|it|the( typed)? (draft|message|text|field|line)( \w+)?)\b[^?]*$"#,
        #"^i('ll| will|'m going to) (clear|delete|remove|undo|erase) (that|it|the|what)\b[^?]*$"#,
        #"^i'll set (the|a|your) (reminder|timer)\b[^?]*$"#,
        #"^(the )?lookup (didn't|did not|doesn't) (settle|help|say|tell|decide)\b[^,;:]*(, so i('ll| need to) (ask|check)\b[^,;:]*)?$"#,
        #"^(opening|clicking|scrolling) (the|it|his|her|their|\w+'s)\b[^,;:]* first\b[^,;:]*$"#,
    ]

    /// "I'll open the shop at nine" is a plan, not a step.
    private nonisolated static let aPlan = #"\b(tomorrow|tonight|later|monday|tuesday|wednesday|thursday|friday|saturday|sunday|at (\d|noon|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve))\b"#

    private nonisolated static let fillerWords: Set<String> = [
        "i", "i'll", "i'm", "im", "ill", "the", "a", "an", "to", "and", "now", "on", "it", "it's", "of", "for", "your", "you",
        "that", "this", "is", "so", "with", "in", "my", "me", "be", "will", "just", "right", "then", "okay", "ok",
    ]

    nonisolated static func contentWords(_ text: String) -> Set<String> {
        Set(words(text.lowercased()).map { $0.trimmingCharacters(in: .punctuationCharacters) }.filter { !$0.isEmpty && !fillerWords.contains($0) })
    }

    nonisolated static func wordBudget(_ mode: Mode) -> Int {
        mode == .brainstorm || mode == .study ? 60 : 40
    }

    nonisolated static func sentences(_ text: String) -> [String] {
        var sentences: [String] = [], current = ""
        let characters = Array(text)
        for (i, character) in characters.enumerated() {
            current.append(character)
            let next = i + 1 < characters.count ? characters[i + 1] : " "
            if ".!?".contains(character), next.isWhitespace { sentences.append(current); current = "" }
        }
        if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { sentences.append(current) }
        return sentences
    }

    /// The whole sentences of `text` that fit what's left of the budget, and whether any was
    /// left out. A sentence ends at . ! or ? followed by a space or the end ("$2.4" doesn't).
    /// The first sentence of a step is always kept.
    nonisolated static func fit(_ text: String, used: Int, budget: Int) -> (text: String, cut: Bool) {
        var kept = "", count = used
        for sentence in sentences(text) {
            let n = words(sentence).count
            if count + n > budget, !(kept.isEmpty && used == 0) { return (kept.trimmingCharacters(in: .whitespaces), true) }
            kept += sentence
            count += n
        }
        return (kept.trimmingCharacters(in: .whitespaces), false)
    }

    private func say(_ text: String) {
        guard speaks else { return }
        guard !cutOff else { return }
        let (text, cut) = Self.fit(text.withoutWrittenSilence, used: spokenWords, budget: Self.wordBudget(Settings.mode))
        cutOff = cut
        guard !text.isEmpty else { return }
        spokenWords += Self.words(text).count
        voice(text)
    }

    /// Says what is left of a finished reply. A cut one still asks its closing question, the part
    /// he has to answer; by then the sentences before it may already have been said one by one.
    private func sayReply(_ rest: String, of reply: String) {
        // Nothing said yet: an odd line beats silence. Otherwise what is only narration is left out.
        let news = Self.sentences(rest).filter { !Self.isNarration($0) }.joined()
        let rest = Self.unsaid(spokenText.isEmpty ? Self.withoutNarration(rest.isEmpty ? reply : rest) : Self.withoutNarration(news), after: spokenText, handedOff: handedOff && narrated)
        if !rest.isEmpty { say(rest) }
        guard cutOff else { return }
        // The voice stopped early: the first question it left out still gets asked.
        let questions = Self.sentences(reply).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { $0.hasSuffix("?") }
        guard let question = questions.first(where: { !spokenText.contains($0) }) else { return }
        voice(question)
    }

    private func voice(_ text: String) {
        guard speaks else { return }
        spokenText += (spokenText.isEmpty ? "" : " ") + text
        let text = withoutPrivateFigures(text)
        guard !text.isEmpty else { return }
        if let onVoice { return onVoice(text) }
        speaker.speak(text) { [weak self] pcm in
            MainActor.assumeIsolated { self?.onEvent?(.audio(pcm)) }
        }
    }

    /// The running turn is a job from the back office that didn't work out.
    private var isFailedReport: Bool { turnWords.hasPrefix("BACK OFFICE (") && !turnWords.hasPrefix("BACK OFFICE (completed)") }

    private func withoutPrivateFigures(_ text: String) -> String {
        guard PrivateFigures.has(text) else { return text }
        let report = turnWords.hasPrefix("BACK OFFICE"), his = report ? "" : turnWords
        guard !PrivateFigures.wasAsked(his, report: report, earlier: exchanges) else { return text }
        // A sum he asked for with his own numbers, and a problem he is studying.
        if did.contains(where: { $0.hasPrefix("calculate") }), his.contains(where: \.isNumber) { return text }
        if Settings.mode == .study, !report, text.range(of: #"\b(account|balance|stripe|bank|mrr|revenue)\b"#, options: [.regularExpression, .caseInsensitive]) == nil { return text }
        let (kept, hid) = PrivateFigures.hidden(in: text, sparing: his)
        guard hid else { return text }
        let first = hiddenText.isEmpty
        hiddenText += (first ? "" : " ") + text
        onPrivate?(hiddenText)
        guard first else { return kept }
        // The question he has to answer stays last.
        let note = "The figure's on screen."
        return kept.isEmpty ? note : kept.hasSuffix("?") ? note + " " + kept : kept + " " + note
    }

    private func finish(_ failure: LiveFailure) {
        guard !closed else { return }
        let handler = onEvent
        close()
        handler?(.closed(failure))
    }

    // MARK: Request

    static func body(messages: [[String: Any]], model: String = Settings.claudeModel, mode: Mode = Settings.mode) -> [String: Any] {
        let (thinking, effort) = speed(model: model, mode: mode)
        var body: [String: Any] = [
            "model": model,
            "max_tokens": 16000,
            "system": system(for: mode),
            "tools": tools,
            "messages": messages,
            "thinking": thinking,
            "output_config": ["effort": effort],
            // The growing turn. Tools and rules have their own marker on the last system block.
            "cache_control": ["type": "ephemeral"],
        ]
        // The fallback model may not take between_tools; a refusal then just ends the turn.
        if thinking["type"] as? String != "between_tools" { body["fallbacks"] = "default" }
        return body
    }

    /// How hard the model thinks before each step. Doing things on the Mac (Work, Assist) wants
    /// the next click fast: on Sonnet, no thinking between tool calls at all. Plan and Study
    /// are conversations where a moment of thought pays off.
    nonisolated static func speed(model: String, mode: Mode) -> (thinking: [String: Any], effort: String) {
        let doing = mode == .work || mode == .assist
        if model.contains("sonnet") {
            return doing ? (["type": "between_tools"], "low") : (["type": "adaptive"], "medium")
        }
        // Opus can't switch thinking off; effort is the only dial.
        return (["type": "adaptive"], mode == .work ? "low" : "medium")
    }

    /// The rules, then what Jarvis knows about the user, which changes rarely enough to cache.
    /// Each turn starts a fresh `messages`, so the automatic marker alone never finds last
    /// turn's entry: the marker on the last block makes tools + system one cached prefix that
    /// every new request reads. One hour, because he talks in bursts with gaps between.
    static var system: [[String: Any]] { system(for: Settings.mode) }

    static func system(for mode: Mode) -> [[String: Any]] {
        var blocks: [[String: Any]] = [["type": "text", "text": Prompt.instruction + "\n\n" + Prompt.claudeAddendum]]
        if let brain = Knowledge.brain {
            blocks.append(["type": "text", "text": "THEIR LIFE AND BUSINESS IN SHORT (shared brain; use the lookup tool for detail)\n" + brain])
        }
        if let profile = Settings.profile {
            blocks.append(["type": "text", "text": "WHAT YOU KNOW ABOUT \(Settings.userName.uppercased()) (from profile.md; trust what's on screen over it)\n" + profile])
        }
        blocks.append(["type": "text", "text": Prompt.modeRules(mode)])
        if let tone = Personality.promptLines() { blocks.append(["type": "text", "text": tone]) }
        blocks[blocks.count - 1]["cache_control"] = ["type": "ephemeral", "ttl": "1h"]
        return blocks
    }

    /// A request that only writes the cache: same tools and system, nothing to answer.
    static func warmUpBody() -> [String: Any] {
        var body = Self.body(messages: [["role": "user", "content": "."]])
        body["max_tokens"] = 0
        // Automatic caching would key the entry to the placeholder.
        body.removeValue(forKey: "cache_control")
        return body
    }

    /// Gemini-style declarations as Messages API tools.
    static let tools: [[String: Any]] = Toolbox.functions.compactMap { function in
        guard let name = function["name"] as? String else { return nil }
        let schema = (function["parameters"] as? [String: Any]).map(jsonSchema) ?? ["type": "object", "properties": [String: Any]()]
        return ["name": name, "description": function["description"] as? String ?? "", "input_schema": schema]
    }

    /// Gemini writes types in capitals; JSON Schema wants them lowercase.
    static func jsonSchema(_ value: [String: Any]) -> [String: Any] {
        var schema: [String: Any] = [:]
        for (key, item) in value {
            switch item {
            case let text as String where key == "type": schema[key] = text.lowercased()
            case let nested as [String: Any]: schema[key] = jsonSchema(nested)
            default: schema[key] = item
            }
        }
        return schema
    }

    static func toolResult(_ response: ToolResponse) -> [String: Any] {
        var content: [[String: Any]] = []
        if JSONSerialization.isValidJSONObject(response.body),
           let data = try? JSONSerialization.data(withJSONObject: response.body, options: [.sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            content.append(["type": "text", "text": text])
        }
        if let screenshot = response.screenshot { content.append(image(screenshot)) }
        var result: [String: Any] = ["type": "tool_result", "tool_use_id": response.id, "content": content]
        if response.body["error"] != nil { result["is_error"] = true }
        return result
    }

    static func image(_ jpeg: Data) -> [String: Any] {
        ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString()]]
    }

    static func text(of content: [[String: Any]]) -> String {
        content.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }
            .joined(separator: " ").withoutWrittenSilence
    }

    nonisolated private static func request(_ body: [String: Any], key: String) throws -> URLRequest {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue(version, forHTTPHeaderField: "anthropic-version")
        request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// The same reply as `post`, built from the event stream, with each piece of text passed on as it comes.
    nonisolated static func stream(_ body: [String: Any], key: String, onText: @escaping @Sendable (String) async -> Void) async throws -> [String: Any] {
        var body = body
        body["stream"] = true
        let (bytes, response) = try await URLSession.shared.bytes(for: try request(body, key: key))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            var data = Data()
            for try await byte in bytes { data.append(byte) }
            throw failure(status: status, json: (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:])
        }
        var events = StreamEvents()
        for try await line in bytes.lines {
            guard line.hasPrefix("data:") else { continue }
            let data = Data(line.dropFirst(5).trimmingCharacters(in: .whitespaces).utf8)
            guard let event = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            if let text = try events.apply(event) { await onText(text) }
        }
        guard events.stopReason != nil else { throw URLError(.networkConnectionLost) }
        return events.reply
    }

    nonisolated static func post(_ body: [String: Any], key: String) async throws -> [String: Any] {
        let (data, response) = try await URLSession.shared.data(for: try request(body, key: key))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard status == 200 else { throw failure(status: status, json: json) }
        return json
    }

    nonisolated static func failure(status: Int, json: [String: Any]) -> LiveFailure {
        let message = (json["error"] as? [String: Any])?["message"] as? String ?? "Claude answered with HTTP \(status)."
        // A 400 like any other, but trying again can't help until he raises it.
        if message.lowercased().contains("usage limit") {
            return LiveFailure(kind: .billing, detail: "Claude's monthly spending limit for Jarvis is used up. Raise it in the Claude Console under Limits.")
        }
        switch status {
        case 401, 403: return LiveFailure(kind: .invalidKey, detail: message)
        case 402: return LiveFailure(kind: .billing, detail: message)
        case 429: return LiveFailure(kind: .rateLimited, detail: message)
        case 500...599: return LiveFailure(kind: .unavailable, detail: message)
        default:
            return LiveFailure(kind: message.lowercased().contains("credit balance") ? .billing : .unknown, detail: message)
        }
    }

    /// Returns a problem to show the user, or nil when the key looks usable.
    nonisolated static func checkKey(_ key: String) async -> String? {
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/models/\(model)")!)
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue(version, forHTTPHeaderField: "anthropic-version")
        request.timeoutInterval = 10
        do {
            let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200 { return nil }
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            return failure(status: status, json: json).detail
        } catch {
            return "Couldn't reach Claude: \(error.localizedDescription)"
        }
    }
}

/// A piece of what the user said, as it goes to Claude.
/// Puts a streamed reply back together into the shape a plain request returns.
struct StreamEvents {
    private(set) var blocks: [[String: Any]] = []
    private var json: [Int: String] = [:]
    private(set) var stopReason: String?
    /// Token counts: input and cache figures from message_start, output from message_delta.
    private(set) var usage: [String: Any] = [:]

    var reply: [String: Any] { ["content": blocks, "stop_reason": stopReason ?? "end_turn", "usage": usage] }

    /// Applies one event; returns new text to speak, if any.
    mutating func apply(_ event: [String: Any]) throws -> String? {
        let index = event["index"] as? Int ?? 0
        switch event["type"] as? String {
        case "content_block_start":
            guard var block = event["content_block"] as? [String: Any] else { return nil }
            if block["type"] as? String == "tool_use" { json[index] = ""; block["input"] = [String: Any]() }
            while blocks.count < index { blocks.append(["type": "text", "text": ""]) }
            if index < blocks.count { blocks[index] = block } else { blocks.append(block) }
            // Text blocks are joined with a space, like the plain reply.
            if block["type"] as? String == "text", blocks[..<index].contains(where: { $0["type"] as? String == "text" && !($0["text"] as? String ?? "").isEmpty }) {
                return " "
            }
        case "content_block_delta":
            guard index < blocks.count, let delta = event["delta"] as? [String: Any] else { return nil }
            switch delta["type"] as? String {
            case "text_delta":
                let text = delta["text"] as? String ?? ""
                blocks[index]["text"] = (blocks[index]["text"] as? String ?? "") + text
                return text
            case "input_json_delta": json[index, default: ""] += delta["partial_json"] as? String ?? ""
            case "thinking_delta": blocks[index]["thinking"] = (blocks[index]["thinking"] as? String ?? "") + (delta["thinking"] as? String ?? "")
            case "signature_delta": blocks[index]["signature"] = (blocks[index]["signature"] as? String ?? "") + (delta["signature"] as? String ?? "")
            case "citations_delta":
                if let citation = delta["citation"] { blocks[index]["citations"] = (blocks[index]["citations"] as? [Any] ?? []) + [citation] }
            default: break
            }
        case "content_block_stop":
            if index < blocks.count, blocks[index]["type"] as? String == "text", !(blocks[index]["text"] as? String ?? "").isEmpty { return "\n" }
            if let raw = json.removeValue(forKey: index), index < blocks.count {
                let input = raw.isEmpty ? [String: Any]() : (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] ?? [:]
                blocks[index]["input"] = input
            }
        case "message_start":
            if let start = (event["message"] as? [String: Any])?["usage"] as? [String: Any] { usage.merge(start) { _, new in new } }
        case "message_delta":
            if let more = event["usage"] as? [String: Any] { usage.merge(more) { _, new in new } }
            if let reason = (event["delta"] as? [String: Any])?["stop_reason"] as? String { stopReason = reason }
        case "error":
            let error = event["error"] as? [String: Any]
            let overloaded = error?["type"] as? String == "overloaded_error"
            throw ClaudeClient.failure(status: overloaded ? 529 : 500, json: ["error": error ?? [:]])
        default: break
        }
        return nil
    }
}

struct Heard {
    /// The words not acted on yet.
    var part: String
    /// The whole sentence so far, which can fix words the recognizer first got wrong.
    var full: String
    /// The user has stopped talking.
    var final: Bool
    /// Nothing of this sentence went to Claude before.
    var first: Bool
    /// Jarvis says a quick "On it" first.
    var filler = true
    /// Came in through the microphone, so it can be a piece of something longer.
    var spoken = false
    /// Already went in piece by piece, without any result.
    var missed = false

    func merged(with next: Heard) -> Heard {
        Heard(part: part + " " + next.part, full: next.full, final: next.final, first: first, filler: filler && next.filler, spoken: spoken && next.spoken)
    }

    static func missed(_ words: String) -> String {
        "The user finished talking. All of it: \"\(words)\". Nothing has been done about it yet. Read it as one request and do every part, or answer it. Reply with an empty message only if it wasn't meant for you or it stops partway."
    }

    /// For a task that is already running.
    var whileWorking: String {
        "While you were working they said: \"\(part)\".\(final ? "" : " They are still talking.") If it corrects or adds to this task, adjust now. If it is something else, finish this and then do that too, before you end your turn. Drop neither. If they stopped you, do only what they say now."
    }

    var message: String {
        if missed { return Self.missed(part) }
        if first && final { return part }
        if final {
            return "The user finished talking. Whole sentence: \"\(full)\". You already acted on the start of it. Now do the rest: \"\(part)\""
        }
        return "The user is still talking. So far: \"\(full)\". New words: \"\(part)\". Act now on any part that is already clear, in order. Say nothing unless you must ask; if nothing is clear yet, reply with an empty message."
    }
}

/// One thing the user says, turned into text on this Mac.
final class Dictation {
    private static let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
    private static let recognizer: SFSpeechRecognizer? = {
        let locales = Locale.current.region?.identifier == "IN" ? ["en-IN", "en-US"] : ["en-US", "en-IN"]
        return locales.lazy.compactMap { SFSpeechRecognizer(locale: Locale(identifier: $0)) }.first { $0.supportsOnDeviceRecognition }
            ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    }()

    private let request = SFSpeechAudioBufferRecognitionRequest()
    private var task: SFSpeechRecognitionTask?
    private var best = ""
    private var delivered = false
    private let onPartial: (Dictation, String) -> Void
    private let onFinal: (Dictation, String) -> Void
    /// How many words of this sentence already went to Claude.
    var submittedWords = 0

    /// Asks for Speech Recognition once. Calls back on the main queue with a problem, or nil.
    static func prepare(_ done: @escaping (String?) -> Void) {
        func check() -> String? {
            guard recognizer != nil else { return "This Mac has no English speech recognizer." }
            switch SFSpeechRecognizer.authorizationStatus() {
            case .authorized: return nil
            default: return "Jarvis needs the Speech Recognition permission to hear you with Claude. Turn it on in System Settings > Privacy & Security."
            }
        }
        guard SFSpeechRecognizer.authorizationStatus() == .notDetermined else {
            return DispatchQueue.main.async { done(check()) }
        }
        SFSpeechRecognizer.requestAuthorization { _ in DispatchQueue.main.async { done(check()) } }
    }

    init(onPartial: @escaping (Dictation, String) -> Void = { _, _ in }, onFinal: @escaping (Dictation, String) -> Void) {
        self.onPartial = onPartial
        self.onFinal = onFinal
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.contextualStrings = ["Jarvis", "Notion", "iMessage"] + Settings.vocabulary
        if let recognizer = Self.recognizer {
            request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
            // Holds on to this object until the recognizer is done with it.
            task = recognizer.recognitionTask(with: request) { result, error in
                let text = result?.bestTranscription.formattedString
                let isFinal = result?.isFinal == true || error != nil
                DispatchQueue.main.async {
                    if let text, !text.isEmpty { self.best = text }
                    if isFinal { self.deliver() } else if let text, !text.isEmpty, !self.delivered { self.onPartial(self, text) }
                }
            }
        }
    }

    func add(_ chunk: Data) {
        let frames = AVAudioFrameCount(chunk.count / 2)
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: frames) else { return }
        buffer.frameLength = frames
        chunk.withUnsafeBytes { buffer.int16ChannelData![0].update(from: $0.bindMemory(to: Int16.self).baseAddress!, count: Int(frames)) }
        request.append(buffer)
    }

    func finish() {
        request.endAudio()
        if task == nil { deliver() }
    }

    func cancel() {
        delivered = true
        task?.cancel()
        task = nil
    }

    private func deliver() {
        guard !delivered else { return }
        delivered = true
        task = nil
        onFinal(self, best.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// Jarvis's voice: the old Jarvis phone agent's ElevenLabs voice, streamed as 24 kHz PCM16
/// so it plays through the agent's echo-cancelled player like any other reply. Without an
/// ElevenLabs key, or when ElevenLabs fails before the first sound, the Mac's own voice reads
/// it instead. Call from the main queue; `onPCM` is called there too.
final class Speaker {
    private static let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24000, channels: 1, interleaved: true)!
    private static let voice: AVSpeechSynthesisVoice? = {
        let english = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == "en-GB" || $0.language == "en-US" }
        // A British voice suits Jarvis; the best quality one wins.
        return english.max { ($0.quality.rawValue, $0.language == "en-GB" ? 1 : 0) < ($1.quality.rawValue, $1.language == "en-GB" ? 1 : 0) }
            ?? AVSpeechSynthesisVoice(language: "en-GB")
    }()
    /// About 0.2 s of audio per chunk: small enough to start fast, big enough not to stutter.
    private static let chunkBytes = 9600

    private let synthesizer = AVSpeechSynthesizer()
    private var converter: AVAudioConverter?
    private var generation = 0
    private var streaming: Task<Void, Never>?

    func speak(_ text: String, onPCM: @escaping (Data) -> Void) {
        let current = generation
        guard let key = Settings.elevenLabsKey else { return speakLocally(text, generation: current, onPCM: onPCM) }
        let request = Self.elevenLabsRequest(text, key: key)
        // One reply after another, never two voices at once.
        let previous = streaming
        streaming = Task { @MainActor [weak self] in
            await previous?.value
            var started = false
            do {
                guard self?.generation == current else { return }
                let (bytes, response) = try await URLSession.shared.bytes(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                var chunk = Data()
                chunk.reserveCapacity(Self.chunkBytes)
                for try await byte in bytes {
                    chunk.append(byte)
                    guard chunk.count >= Self.chunkBytes else { continue }
                    guard self?.generation == current else { return }
                    started = true
                    onPCM(chunk)
                    chunk = Data()
                }
                if chunk.count % 2 == 1 { chunk.removeLast() }
                if !chunk.isEmpty, self?.generation == current { onPCM(chunk) }
            } catch {
                guard !started, !Task.isCancelled, let self, self.generation == current else { return }
                self.speakLocally(text, generation: current, onPCM: onPCM)
            }
        }
    }

    /// Voice speed: slower in Plan mode, slower still while he studies.
    static var pace = 1.0

    static func pace(mode: Mode, studying: Bool) -> Double {
        studying || mode == .study ? 0.82 : mode == .brainstorm ? 0.92 : 1.0
    }

    static func elevenLabsRequest(_ text: String, key: String, pace: Double = Speaker.pace) -> URLRequest {
        var components = URLComponents(string: "https://api.elevenlabs.io/v1/text-to-speech/\(Settings.elevenLabsVoice)/stream")!
        components.queryItems = [URLQueryItem(name: "output_format", value: "pcm_24000")]
        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(key, forHTTPHeaderField: "xi-api-key")
        let body: [String: Any] = [
            "text": text,
            "model_id": Settings.elevenLabsModel,
            "voice_settings": ["stability": 0.5, "similarity_boost": 0.8, "style": 0.1, "use_speaker_boost": true, "speed": pace],
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }

    private func speakLocally(_ text: String, generation current: Int, onPCM: @escaping (Data) -> Void) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = Self.voice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * Float(Self.pace)
        synthesizer.write(utterance) { [weak self] buffer in
            guard let self, let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0, let data = self.convert(pcm) else { return }
            DispatchQueue.main.async {
                guard self.generation == current else { return }
                onPCM(data)
            }
        }
    }

    // MARK: Fillers

    private static let fillers: [Mode: [String]] = [
        .assist: ["On it.", "Got it.", "Sure, one sec.", "Yep, on it.", "Okay."],
        .work: ["On it.", "Got it.", "Yep."],
        .brainstorm: ["Mm, okay.", "Good one, let me think.", "Okay, thinking."],
        .study: ["Okay, let's see.", "Sure, step by step.", "Alright."],
    ]
    private var cachedFillers: [String: Data] = [:]

    /// Renders the fillers once per call, so they play the instant a request lands.
    func warmFillers() {
        guard let key = Settings.elevenLabsKey, cachedFillers.isEmpty else { return }
        let phrases = Set(Self.fillers.values.flatMap { $0 })
        for phrase in phrases {
            let request = Self.elevenLabsRequest(phrase, key: key)
            Task { @MainActor [weak self] in
                guard let (data, response) = try? await URLSession.shared.data(for: request),
                      (response as? HTTPURLResponse)?.statusCode == 200, data.count > 1000 else { return }
                self?.cachedFillers[phrase] = data.count % 2 == 0 ? data : data.dropLast()
            }
        }
    }

    func filler(for mode: Mode, onPCM: @escaping (Data) -> Void) {
        let phrases = Self.fillers[mode] ?? ["On it."]
        if let ready = phrases.shuffled().lazy.compactMap({ self.cachedFillers[$0] }).first { return onPCM(ready) }
        speakLocally(phrases[0], generation: generation, onPCM: onPCM)
    }

    func stop() {
        generation += 1
        streaming?.cancel()
        streaming = nil
        synthesizer.stopSpeaking(at: .immediate)
    }

    private func convert(_ buffer: AVAudioPCMBuffer) -> Data? {
        if converter?.inputFormat != buffer.format { converter = AVAudioConverter(from: buffer.format, to: Self.target) }
        guard let converter else { return nil }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * Self.target.sampleRate / buffer.format.sampleRate) + 64
        guard let result = AVAudioPCMBuffer(pcmFormat: Self.target, frameCapacity: capacity) else { return nil }
        var fed = false
        var error: NSError?
        converter.convert(to: result, error: &error) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, result.frameLength > 0, let channel = result.int16ChannelData else { return nil }
        return Data(bytes: channel[0], count: Int(result.frameLength) * 2)
    }
}

extension String {
    /// "Checking Klaus's reply now. (silent)": the prompt asks for "(silent)" when there is nothing
    /// to say, and it must never reach his ears, whatever came before it.
    var withoutWrittenSilence: String {
        replacingOccurrences(of: #"[(\[*]\s*silent\s*[)\]*]"#, with: "", options: [.regularExpression, .caseInsensitive]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
