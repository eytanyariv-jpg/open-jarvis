import AppKit
import Combine
import os

/// Ties the pieces together: mic and screen to Gemini, Gemini's voice and tool calls to the Mac.
@MainActor
final class Agent: ObservableObject {
    enum Phase: Equatable {
        /// Not set up yet.
        case off
        /// Hung up. The wake word or the Connect button starts the next call.
        case disconnected
        case connecting, ready
        case failed(String)
    }

    @Published private(set) var phase: Phase = .off { didSet { updateMood() } }
    /// Mic off and replies as text, for typing instead of talking.
    @Published private(set) var quiet = false
    var isOnCall: Bool { phase == .ready || phase == .connecting }
    /// No call, but set up for one: hung up, or the last one failed.
    private var isWaiting: Bool { if case .failed = phase { return true } else { return phase == .disconnected } }
    /// The latest exchange.
    private var heardText = ""
    /// What Jarvis typed for the request in heardText.
    private var wroteForHim = ""
    private var loggedHeard = ""
    private var saidText = ""
    private var saidAt = Date.distantPast
    /// Gemini refused the key; the argument says why.
    var onKeyRejected: ((String) -> Void)?
    /// Called right before tools run.
    var onTask: (() -> Void)?
    /// The back office's latest answer, for the menu bar panel.
    @Published private(set) var lastJarvisReply: JarvisLink.Reply?
    /// Jobs handed to the back office that haven't answered yet.
    @Published private(set) var jarvisJobs = 0
    /// The user's tools as the back office sees them. Nil until first checked.
    @Published private(set) var tools: [Tools.Server]?
    @Published private(set) var checkingTools = false
    @Published private(set) var toolsProblem: String?
    @Published private(set) var mode = Settings.mode

    let tasks = JarvisTasks.shared
    private var currentTask: UUID?
    private let transcriber = Transcriber()
    private var transcript: [String] = []
    @Published private(set) var isTranscribing = false

    /// A task from the task sheet or a transcript: connects first if no call is up.
    func ask(_ text: String) {
        if !isOnCall || remoteSilent { start() }
        submit(text)
    }

    /// Meeting mode (MeetingSession): hears both sides of the call, shows talking points and
    /// follow-up questions in a window screen sharing can't see, saves the transcript, and gives
    /// the action items when it ends. No call runs meanwhile, so Jarvis never talks over it.
    @Published private(set) var inMeeting = false
    private var meetingWatch: AnyCancellable?

    func toggleMeeting(title: String? = nil, goal: String? = nil) {
        let session = MeetingSession.shared
        if session.isLive {
            session.stop()
            NSSound(named: "Pop")?.play()
            return
        }
        if isTranscribing { return overlay.showCaption("Stop transcribing first (Option Shift D).", for: 2.5) }
        endRemote()
        if isOnCall { hangUp() }
        do {
            try session.start(title: title, goal: goal)
        } catch {
            return overlay.showCaption(error.localizedDescription, for: 4)
        }
        NSSound(named: "Tink")?.play()
        overlay.showCaption("● Meeting mode on. Option Shift M to end.", for: 2.5)
    }

    /// Option+Shift+D or the pill's mic: talk, press again, and the cleaned-up text lands in
    /// whatever field had the cursor, like a dictation app. Jarvis doesn't act on it.
    func toggleTranscribing() {
        if isTranscribing { return stopTranscribing() }
        // The last one is still being cleaned up; a new one would paste over his talking.
        guard !isFormatting else { return overlay.showCaption("✎ Still typing the last one…", for: 1.2) }
        endRemote()
        transcript = []
        let front = NSWorkspace.shared.frontmostApplication
        transcribeTarget = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        if let claude = client as? ClaudeClient, phase == .ready {
            claude.transcribing = true
        } else {
            do {
                transcriber.onPartial = { [weak self] text in self?.overlay.showCaption("✎ " + text) }
                try transcriber.start { [weak self] text in self?.transcribed(piece: text, last: true) }
            } catch {
                overlay.showCaption(error.localizedDescription, for: 4)
                return
            }
        }
        isTranscribing = true
        NSSound(named: "Tink")?.play()
        overlay.showCaption("✎ Listening. Press again when you're done.", for: 2.5)
    }

    /// The app that had the cursor when transcribing began; the text goes back there.
    private var transcribeTarget: NSRunningApplication?

    private func stopTranscribing() {
        isTranscribing = false
        NSSound(named: "Pop")?.play()
        if transcriber.isRunning { return transcriber.stop() }
        // The last sentence may still be on its way from dictation.
        let claude = client as? ClaudeClient
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            claude?.transcribing = false
            self?.transcriptDone()
        }
    }

    /// Pieces are kept until the end, then cleaned up and pasted once.
    private func transcribed(piece text: String, last: Bool = false) {
        if !text.isEmpty {
            transcript.append(text)
            overlay.showCaption("✎ " + text, for: 1.5)
        }
        if last { transcriptDone() }
    }

    private func transcriptDone() {
        let raw = transcript.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        transcript = []
        let target = transcribeTarget
        transcribeTarget = nil
        guard !raw.isEmpty else { return overlay.showCaption("Didn't catch anything.", for: 1.5) }
        isFormatting = true
        overlay.showCaption("✎ Cleaning it up…")
        Task { [weak self] in
            let text = await DictationFormat.format(raw, app: target?.localizedName, key: Settings.apiKey)
            guard let self else { return }
            self.isFormatting = false
            if let target, !target.isActive { target.activate() }
            try? await Task.sleep(nanoseconds: target?.isActive == false ? 250_000_000 : 60_000_000)
            Transcriber.paste(text)
            self.overlay.showCaption("✓ " + text, for: 1.8)
            self.tasks.add(.transcript, text, state: .done)
        }
    }

    /// Between letting go and the text landing, for the pill's mic button.
    @Published private(set) var isFormatting = false


    @Published private(set) var autoRoute = Settings.autoRoute

    func setAutoRoute(_ on: Bool) {
        Settings.autoRoute = on
        autoRoute = on
        if isOnCall { overlay.showCaption(on ? "Auto mode" : "\(mode.title) mode", for: 1.5) }
    }

    /// Picked by hand (panel or by asking): that mode sticks until Auto is back on.
    func pickMode(_ new: Mode) {
        if autoRoute { setAutoRoute(false) }
        setMode(new)
    }

    func setMode(_ new: Mode) {
        Settings.mode = new
        guard mode != new else { return }
        mode = new
        overlay.mode = new
        gate.tail = MicGate.tail(engine: Settings.engine, mode: new)
        if isOnCall { overlay.showCaption("\(new.title) mode", for: 1.5) }
        updateMood()
    }

    /// Asks Claude Code which of the user's tools the back office can reach. Takes a while:
    /// every server gets a health check.
    func refreshTools() {
        guard !checkingTools else { return }
        checkingTools = true
        Task {
            do {
                tools = try await Tools.list()
                toolsProblem = nil
            } catch {
                toolsProblem = error.localizedDescription
            }
            checkingTools = false
        }
    }

    private let log = Logger(subsystem: "local.jarvis.mac", category: "agent")
    private let overlay = Overlay()
    private let audio = AudioIO()
    private let wake = WakeListener()
    private lazy var toolbox = Toolbox(overlay: overlay)

    private var client: VoiceBackend?
    private var resumeHandle: String?
    /// The last few exchanges, for connections that can't be resumed. Kept in memory only.
    private var history: [Exchange] = []
    private var startedFresh = true
    private var failedAttempts = 0
    private var reconnectTask: Task<Void, Never>?
    private var reconnectWhenIdle = false
    private var activity: NSObjectProtocol?
    private var hangUpAfterReply = false
    private var quitAfterHangUp = false
    private var introduceVoice = false
    private var voiceIsNew = false
    /// What the current connection answers with.
    private var output = OutputModality.audio
    /// Set once Gemini turns TEXT down, so it is asked only once per launch.
    private var textRefused = false

    private var queue: [[ToolCall]] = []
    private var running: [ToolCall] = []
    private var worker: Task<Void, Never>?
    /// The worker's tools have run and it is handing over their results. A batch with `done` in it
    /// ends the turn right there, before `worker` is cleared, and that end must still count.
    private var isReporting = false
    private var hasNoWork: Bool { (worker == nil || isReporting) && queue.isEmpty }
    private var cancelledCalls: Set<String> = []
    /// From the first tool call to the end of the model's turn, thinking in between included.
    private var taskRunning = false
    /// Tool names used for the current request, for the time-saved count.
    private var requestTools: [String] = []
    /// The task has used the mouse or keyboard, not just looked or pointed.
    private var usedHands = false
    private var halt = Halt()
    private var takeover = Takeover()

    private var gate = MicGate(tail: MicGate.tail(engine: Settings.engine, mode: Settings.mode))
    /// Mic audio waiting for the connection to come up.
    private var pending: [MicGate.Action] = []
    private var capturing = false
    /// The last picture sent on the video stream of this connection.
    private var sentFingerprint: [UInt8] = []
    private var lastFrameAt = Date.distantPast
    private var lastSpeechAt = Date.distantPast

    private var escapeMonitor: Any?
    private var mouseMonitor: Any?
    /// Stands in for the mic's clock while it is off.
    private var quietTimer: Timer?
    /// This call was started by saying the name.
    private var wasCalled = false
    /// Typed while the connection wasn't up yet.
    private var typedText: String?

    private var heardIsOld = true
    private var saidIsOld = true
    private var announceReady = false

    init() {
        audio.onChunk = { [weak self] pcm, detector in
            MainActor.assumeIsolated { self?.heard(pcm, detector) }
        }
        wake.onWake = { [weak self] audio in self?.answer(audio) }
        toolbox.onJarvisReply = { [weak self] reply in self?.jarvisReplied(reply) }
        toolbox.onJarvisHandoff = { [weak self] task in
            self?.jarvisJobs += 1
            if let self, self.remoteDone != nil { self.waitForBackOffice() }
            self?.tasks.add(.backOffice, task)
        }
        toolbox.onToolsListed = { [weak self] servers in self?.tools = servers }
        toolbox.onModeChanged = { [weak self] mode in self?.pickMode(mode) }
        ExtraTools.onFocus = { [weak self] in self?.pickMode(.work) }
        ExtraTools.lastRequest = { [weak self] in
            guard let self else { return nil }
            // The request now running is "pin that" itself; the one before is what he means.
            return self.tasks.items.filter { $0.kind == .voice || $0.kind == .typed }.dropFirst().first?.title
        }
        toolbox.onMeeting = { [weak self] on, title, goal in
            guard let self, on != self.inMeeting else { return }
            // Let the reply about it finish before the call hangs up for the meeting.
            DispatchQueue.main.asyncAfter(deadline: .now() + (on ? 2.5 : 0)) { self.toggleMeeting(title: title, goal: goal) }
        }
        _ = ActivityMemory.shared
        // The meeting window's End button stops it too.
        meetingWatch = MeetingSession.shared.$stage.sink { [weak self] stage in self?.inMeeting = stage == .live }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.isWaiting { return self.waitForWakeWord() }
                guard self.phase == .ready || self.phase == .connecting else { return }
                if !self.quiet { self.startMic() }
                self.connect()
            }
        }
    }

    // MARK: Lifecycle

    /// Starts a call. `announce` says so under the cursor once it is up, for the first run.
    func start(announce: Bool = false, listen: Bool = true) {
        guard Settings.apiKey != nil else { return }
        endRemote()
        stop()
        announceReady = announce
        watchUser()
        if listen { startMic() } else { beQuiet() }
        stayAwake()
        failedAttempts = 0
        connect()
    }

    private func startMic() {
        audio.start(for: .call) { [weak self] error in self?.fail("Microphone problem: \(error.localizedDescription)") }
    }

    /// Everything off, the mic included.
    func stop() {
        if let done = remoteDone {
            remoteDone = nil
            done(nil)
        }
        remoteSilent = false
        reconnectTask?.cancel()
        dropConnection()
        audio.stop()
        endQuiet()
        typedText = nil
        overlay.hide()
        wake.reset()
        gate = MicGate(tail: MicGate.tail(engine: Settings.engine, mode: Settings.mode))
        pending = []
        wasCalled = false
        introduceVoice = false
        // The next call is a new conversation. What was open or said in this one may no longer hold.
        resumeHandle = nil
        history = []
        (heardText, saidText) = ("", "")
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        phase = .off
    }

    /// Keeps macOS from napping a windowless app while it listens.
    private func stayAwake() {
        guard activity == nil else { return }
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Listening")
    }

    // MARK: Hanging up and waking

    /// Ends the call but keeps the app around. The mic goes off with it, unless the user
    /// turned on the wake word.
    func hangUp() {
        log.info("hung up")
        endRemote()
        let audible = speaks
        stop()
        phase = .disconnected
        if audible { NSSound(named: "Bottle")?.play() }
        if quitAfterHangUp {
            Task { try? await Task.sleep(nanoseconds: 600_000_000); NSApp.terminate(nil) }
            return
        }
        waitForWakeWord()
    }

    /// Opens without a call: nothing reaches Claude until he says "Jarvis" or holds Option+Shift+J.
    func idle() {
        stop()
        phase = .disconnected
        waitForWakeWord()
    }

    func wakeWordChanged() {
        if isWaiting {
            waitForWakeWord()
        } else if Settings.wakeWord, !wake.isUsable, !WakeListener.isDenied {
            WakeListener.askPermission {}
        }
    }

    private func waitForWakeWord() {
        wake.reset()
        guard Settings.wakeWord else { return audio.stop() }
        guard wake.isUsable else {
            audio.stop()
            if !WakeListener.isDenied {
                WakeListener.askPermission { [weak self] in
                    guard let self, self.isWaiting, self.wake.isUsable else { return }
                    self.waitForWakeWord()
                }
            }
            return
        }
        stayAwake()
        audio.start(for: .wakeWord) { [weak self] error in
            self?.log.error("wake word mic: \(error.localizedDescription, privacy: .public)")
            // Most likely another app or a device change got in the way.
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                guard let self, self.isWaiting else { return }
                self.waitForWakeWord()
            }
        }
    }

    /// The user said the name. The mic keeps running, and what they said goes out first.
    private func answer(_ spoken: [Data]) {
        // Someone on the call saying the name must not start Jarvis talking.
        guard isWaiting, !MeetingSession.shared.isLive else { return }
        log.info("woken up")
        gate = wake.gate
        pending = [.send(spoken)]
        // Recognized only after the user went quiet, so no pause will follow from the mic.
        // The server needs to hear one, or it waits for the end of the sentence forever.
        if !gate.isOpen { pending += [.send([Data(count: 32000)]), .endStream] }
        wasCalled = true
        if Settings.voiceOutput { NSSound(named: "Pop")?.play() }
        watchUser()
        // The one that heard the name listens on until this one is ready.
        startMic()
        failedAttempts = 0
        connect()
    }

    /// Esc or reaching for the mouse stops whatever is running, except when Jarvis did it
    /// itself. Installed on start: a monitor added before Accessibility is granted stays deaf.
    private func watchUser() {
        if mouseMonitor == nil {
            mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
                guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) != Computer.eventTag else { return }
                MainActor.assumeIsolated { self?.userUsedMouse(event) }
            }
        }
        guard escapeMonitor == nil else { return }
        escapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53,
                  event.cgEvent?.getIntegerValueField(.eventSourceUserData) != Computer.eventTag else { return }
            MainActor.assumeIsolated { _ = self?.interruptByUser(.escape); ScreenInk.shared.clear() }
        }
    }

    private func userUsedMouse(_ event: NSEvent) {
        // Side by side, the user working next to Jarvis is normal; Esc still stops it.
        guard !Settings.sideBySide else { return }
        let isMove = event.type == .mouseMoved || event.type == .leftMouseDragged
        let wantsMouse = !isMove || takeover.moved(x: event.deltaX, y: event.deltaY, at: event.timestamp)
        guard wantsMouse, taskRunning, halt.reason == nil,
              Takeover.isPossible(usedHands: usedHands, isWorking: worker != nil || !queue.isEmpty,
                                  isTalking: audio.isPlaying || Date().timeIntervalSince(saidAt) < 1) else { return }
        log.info("user took the mouse")
        interruptByUser(.mouse)
        // Not over a reply that is still being read.
        if speaks || saidIsOld { overlay.showCaption("It’s all yours.", for: 2) }
    }

    // MARK: Typing

    /// The text box opened. What it says may change the task, and the keys must not mix.
    func pauseForTyping() {
        if taskRunning { interruptByUser(.typing) }
    }

    /// A typed request. One made while connecting goes out as soon as the call is up.
    func submit(_ text: String) {
        guard isOnCall else { return }
        typedText = typedText.map { $0 + "\n" + text } ?? text
        if phase == .ready { sendTyped() }
    }

    private func sendTyped() {
        let client = client
        Task {
            // A task stopped for this still has to report back first.
            await worker?.value
            await sendFrame()
            guard self.client === client, phase == .ready, let text = typedText else { return }
            typedText = nil
            halt.end()
            (heardText, wroteForHim) = (text, "")
            heardIsOld = false
            audio.stopPlayback()
            client?.sendText(text)
        }
    }

    // MARK: Back office

    /// Read out during a call, once the running task has reported back. A banner otherwise.
    private func jarvisReplied(_ reply: JarvisLink.Reply) {
        jarvisJobs = max(0, jarvisJobs - 1)
        if remoteDone != nil { remoteWaiting = max(0, remoteWaiting - 1) }
        tasks.update(tasks.latestBackOffice, state: reply.status == "failed" ? .failed : .done, detail: String(reply.text.prefix(300)))
        lastJarvisReply = reply
        guard isOnCall else { return JarvisLink.notify(reply) }
        let client = client
        Task {
            await worker?.value
            guard self.client === client, phase == .ready else { return JarvisLink.notify(reply) }
            client?.sendText(Prompt.backOfficeReply(reply, spoken: remoteDone == nil))
        }
    }

    // MARK: Tasks from the phone

    private var remoteDone: ((String?) -> Void)?
    /// Back office jobs this phone task handed off and still waits on: the phone gets the
    /// answer, not "on it" (the session used to close before the answer came back).
    private var remoteWaiting = 0
    private var remoteTaskNumber = 0
    private var remoteTask = "", remoteSource = ""
    /// No voice and no mic for a task from a call or a text; the phone does the talking.
    private var remoteSilent = false

    /// Whether he is using Jarvis himself: a call of his own, dictation or meeting notes.
    /// Tasks from outside stay out of it; the relay gives them to the home chat instead.
    var isBusyWithUser: Bool { (isOnCall && !remoteSilent) || isTranscribing || MeetingSession.shared.isLive }

    /// A task from the Jarvis line, through the local endpoint. Runs in a silent session of its
    /// own, closed after, and never in a call he is on.
    func runRemote(_ task: String, source: String, done: @escaping (String?) -> Void) {
        guard !isBusyWithUser, Settings.apiKey != nil else { return done(nil) }
        // The silent session of the task before may still be up.
        if !isOnCall { start(listen: false) }
        remoteSilent = true
        remoteDone = done
        ImprovementLog.shared.began()
        remoteWaiting = 0
        (remoteTask, remoteSource) = (task, source)
        remoteTaskNumber += 1
        overlay.showCaption("📱 " + task, for: 4)
        submit(Prompt.fromPhone(task, source: source))
    }

    /// Counts a back office job for the phone task, and stops waiting on it before the local
    /// server gives the task up as failed (10 min), so the phone still gets what was said.
    private func waitForBackOffice() {
        remoteWaiting += 1
        let task = remoteTaskNumber
        DispatchQueue.main.asyncAfter(deadline: .now() + 480) { [weak self] in
            guard let self, self.remoteTaskNumber == task, self.remoteWaiting > 0 else { return }
            self.remoteWaiting = 0
            self.finishRemoteIfDone()
        }
    }

    private func finishRemoteIfDone() {
        guard let done = remoteDone, hasNoWork, phase == .ready, remoteWaiting == 0 else { return }
        remoteDone = nil
        let said = saidIsOld ? "" : saidText
        // Phone and local-server tasks have no spoken words, so time them here.
        if heardText.isEmpty || heardText == loggedHeard { ImprovementLog.shared.reply(said) }
        done(remoteSource == "text" ? Prompt.textMessage(said, asked: remoteTask) : said)
        Toasts.shared.show("Phone task done", detail: said.isEmpty ? nil : said, icon: "iphone.radiowaves.left.and.right")
        // Back to waiting, without the hang-up sound: he isn't here.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            // Still silent, or he has started a call of his own since.
            guard let self, self.remoteDone == nil, self.remoteSilent else { return }
            self.idle()
        }
    }

    /// Puts a stand-in backend on a silent call, so tests can run a task without the API.
    func attachForTest(_ backend: VoiceBackend, done: @escaping (String?) -> Void) {
        client = backend
        phase = .ready
        remoteSilent = true
        remoteDone = done
        backend.onEvent = { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }
    }

    /// He wants Jarvis while a task from outside has it: the task gives way to a call of his own.
    /// It gets an answer, not a failure, or the relay would run it again from the start.
    private func endRemote() {
        guard remoteSilent else { return }
        let done = remoteDone
        remoteDone = nil
        stop()
        done?("I stopped partway because Jarvis was needed on the Mac. Ask again if you still want it done.")
    }

    /// Option+Shift+J held down: everything said goes in as one request, sent the moment it's let go.
    /// Option+Shift+J. A quick tap turns Jarvis on (a hands-free call) or off; holding it is
    /// push-to-talk, and letting go sends.
    func holdToTalk(_ down: Bool) {
        if down {
            guard !gate.held else { return }
            pressedAt = Date()
            // A silent task from outside isn't his call: a tap then turns his own on.
            wasOnBeforePress = isOnCall && !remoteSilent
            if !wasOnBeforePress { start() } else if quiet { setQuiet(false) }
            gate.held = true
            NSSound(named: "Tink")?.play()
            overlay.showCaption("Listening. Let go to send.", for: 30)
        } else {
            guard gate.held else { return }
            gate.held = false
            if Self.isTap(pressedAt: pressedAt, releasedAt: Date()) {
                _ = gate.release()
                if wasOnBeforePress { hangUp() } else { overlay.showCaption("Jarvis is on. Tap ⌥⇧J again to turn it off.", for: 2.5) }
                return
            }
            let action = gate.release()
            if phase == .ready, pending.isEmpty { transmit(action) } else if action != .nothing { pending.append(action) }
            overlay.showCaption("Sent", for: 0.8)
        }
    }

    private var pressedAt = Date.distantPast
    private var wasOnBeforePress = false

    nonisolated static func isTap(pressedAt: Date, releasedAt: Date) -> Bool {
        releasedAt.timeIntervalSince(pressedAt) < 0.4
    }

    func setQuiet(_ on: Bool) {
        guard isOnCall, on != quiet else { return }
        if remoteSilent { return start() }
        if on {
            audio.stop()
            beQuiet()
        } else {
            endQuiet()
            startMic()
        }
        voiceOutputChanged()
    }

    private func beQuiet() {
        quiet = true
        // Silence keeps the connection alive and lets due reconnects happen, as the mic would.
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.heard(Data(count: 32000), SpeechDetector()) }
        }
        RunLoop.main.add(timer, forMode: .common)
        quietTimer = timer
    }

    private func endQuiet() {
        quietTimer?.invalidate()
        quietTimer = nil
        quiet = false
    }

    private static var now: Double { ProcessInfo.processInfo.systemUptime }

    // MARK: Voice and text

    /// Whether replies are spoken right now.
    private var speaks: Bool { Settings.voiceOutput && !quiet && !remoteSilent }

    func voiceOutputChanged() {
        if speaks { overlay.hideCaption() } else { audio.stopPlayback() }
        saidIsOld = true
        // The modality is fixed when connecting, so switching it takes a new connection.
        if wantedOutput != output { reconnectWhenIdle = true }
    }

    /// The voice is fixed per connection too, and a resumed one falls back to the old voice,
    /// so this starts a fresh one and hands it the history. During a call the new voice says
    /// something, so the user hears what they picked.
    func voiceChanged() {
        voiceIsNew = true
        guard isOnCall, output == .audio, speaks else { return }
        introduceVoice = true
        reconnectWhenIdle = true
    }

    private var wantedOutput: OutputModality { speaks || textRefused ? .audio : .text }

    private func dropConnection() {
        client?.close()
        client = nil
        queue = []
        worker?.cancel()
        taskRunning = false
        halt = Halt()
        toolbox.computer.releaseAll()
        audio.stopPlayback()
        reconnectWhenIdle = false
        hangUpAfterReply = false
        // Whatever comes next is a new exchange, even if the last one was cut short.
        heardIsOld = true
        saidIsOld = true
    }

    private func connect() {
        guard let key = Settings.apiKey else { return }
        reconnectTask?.cancel()
        dropConnection()
        phase = .connecting
        sentFingerprint = []
        output = wantedOutput
        if voiceIsNew {
            voiceIsNew = false
            resumeHandle = nil
        }
        startedFresh = resumeHandle == nil
        let client: VoiceBackend = Settings.engine == .claude ? ClaudeClient() : LiveClient()
        self.client = client
        client.onEvent = { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }
        if let claude = client as? ClaudeClient {
            claude.onTranscript = { [weak self] text in self?.transcribed(piece: text) }
            claude.onPartialTranscript = { [weak self] text in self?.overlay.showCaption("✎ " + text) }
            claude.onWords = { [weak self] text in self?.gate.unfinished = MicGate.soundsUnfinished(text) }
            claude.onPrivate = { [weak self] text in self?.overlay.showCaption(text, for: 12) }
            claude.onModeRouted = { [weak self] mode in self?.setMode(mode) }
            claude.onQuickCommand = { [weak self] call, done in
                guard let self else { return done("gone") }
                if call.name == "hotkey", !QuickCommand.browsers.contains(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "") {
                    return done("not a browser")
                }
                Task { @MainActor in
                    let started = Date()
                    do {
                        _ = try await self.toolbox.run(call)
                        ImprovementLog.shared.tool("quick:" + call.name, seconds: Date().timeIntervalSince(started), error: nil)
                        self.overlay.showCaption("✓ " + QuickCommand.caption(call), for: 1.4)
                        done(nil)
                    } catch {
                        ImprovementLog.shared.tool("quick:" + call.name, seconds: Date().timeIntervalSince(started), error: error.localizedDescription)
                        done(error.localizedDescription)
                    }
                }
            }
            claude.onNameHeard = { [weak self] in
                guard let self, self.interruptByUser(.name) else { return }
                self.overlay.showCaption("Listening", for: 1.2)
            }
        }
        client.connect(apiKey: key, output: output, voice: Settings.voice, tools: Toolbox.declarations, resumeHandle: resumeHandle)
    }

    private func fail(_ message: String) {
        stop()
        phase = .failed(message)
        waitForWakeWord()
        overlay.showCaption(message, for: 10)
    }

    private func connectionClosed(_ failure: LiveFailure) {
        let wasReady = phase == .ready
        log.error("session closed: \(failure.detail, privacy: .public)")
        dropConnection()
        if failure.kind == .modalityRefused, output == .text {
            // gemini-4-live answers only in audio today. Show the transcript of that instead.
            textRefused = true
            return connect()
        }
        if failure.needsUser {
            fail(failure.message)
            if failure.kind == .invalidKey { onKeyRejected?(failure.message) }
            return
        }
        // The task went with the connection, and whoever sent it is still waiting.
        if wasReady, let done = remoteDone {
            remoteDone = nil
            done("I lost the connection to Claude partway, so this may be half done. Ask again if you still want it.")
        }
        // A stale resume handle fails setup; the next try starts a fresh conversation.
        if !wasReady { resumeHandle = nil }
        failedAttempts += 1
        if failure.kind == .unknown, failedAttempts >= 5 {
            let hint = Settings.engine == .claude ? "Claude keeps ending the call. Check the key in the Claude Console." : "Gemini keeps closing the session. Check the key's plan in AI Studio."
            fail(failure.detail.isEmpty ? hint : failure.detail)
            return
        }
        phase = .connecting
        // The routine 10-minute reconnect takes a second and stays invisible; a call that
        // is really gone takes the pointer with it.
        if failedAttempts == 2 {
            overlay.hidePointer()
            overlay.showCaption(failure.message, for: 6)
        }
        let delay = failedAttempts == 1 ? 0.3 : min(30, pow(2, Double(failedAttempts - 1)))
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1e9))
            guard !Task.isCancelled else { return }
            self?.connect()
        }
    }

    private func reconnectIfDue() {
        guard reconnectWhenIdle, phase == .ready, worker == nil, queue.isEmpty, !audio.isPlaying,
              Date().timeIntervalSince(lastSpeechAt) > 2 else { return }
        connect()
    }

    // MARK: Events from Gemini

    private func handle(_ event: LiveEvent) {
        switch event {
        case .ready:
            // Reconnects in the middle of a call are silent.
            if phase != .ready, !remoteSilent { Chimes.play(.wake) }
            phase = .ready
            overlay.show()
            if announceReady {
                announceReady = false
                overlay.showCaption("Ready. Just talk to me. Esc stops me.", for: 5)
            }
            if startedFresh { client?.sendHistory(history) }
            if introduceVoice {
                introduceVoice = false
                client?.sendText("(The user just picked this voice for you. Say one short sentence so they can hear it, in the language you have been speaking.)")
            }
            if wasCalled, !wake.heardMore, Date().timeIntervalSince(lastSpeechAt) > 0.5 {
                // A name alone has no language, and from its sound Gemini picks one at random.
                pending = []
                client?.sendText("(The user called you by your name and is waiting. Say exactly \"Yes?\" and nothing else.)")
            }
            wasCalled = false
            wake.reset()
            if !pending.isEmpty {
                Task {
                    await sendFrame()
                    let waiting = pending
                    pending = []
                    waiting.forEach(transmit)
                }
            }
            if typedText != nil { sendTyped() }
            let current = client
            Task { [weak self] in
                // Only a connection that lasts clears the failure count, or a
                // session that dies right after setup would be retried at full speed.
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                guard let self, let current, self.client === current else { return }
                self.failedAttempts = 0
            }
        case .audio(let pcm):
            if speaks { audio.play(pcm) }
        case .outputText(let text):
            saidText = saidIsOld ? text : saidText + text
            saidIsOld = false
            saidAt = Date()
            heardIsOld = true
            if !speaks || output == .text { overlay.showCaption(saidText) }
        case .inputText(let text):
            // Said in the middle of a task and added to it, so it's still the same request.
            if taskRunning, client is ClaudeClient { heardIsOld = false }
            if heardIsOld { currentTask = tasks.add(.voice, text) } else { tasks.update(currentTask, title: heardText + text) }
            if heardIsOld { ImprovementLog.shared.began(); wroteForHim = "" }
            heardText = heardIsOld ? text : heardText + text
            heardIsOld = false
            halt.heardWords(at: Self.now)
            // Speech too quiet for the local detector still deserves a fresh look.
            if worker == nil, Date().timeIntervalSince(lastFrameAt) > 2 { sendFrameSoon() }
        case .interrupted:
            if worker == nil { taskRunning = false }
            audio.stopPlayback()
            overlay.hideCaption()
            saidIsOld = true
        case .turnComplete:
            finishRemoteIfDone()
            tasks.update(currentTask, state: .done, detail: saidIsOld ? nil : saidText)
            // One entry per request, though a turn completes after every tool round.
            if !heardText.isEmpty, heardText != loggedHeard {
                loggedHeard = heardText
                ImprovementLog.shared.request(heardText, mode: mode.rawValue)
                ImprovementLog.shared.reply(saidIsOld ? "" : saidText)
            } else if remoteDone == nil, hasNoWork {
                ImprovementLog.shared.idle()
            }
            if !saidIsOld {
                history = (history + [Exchange(heard: heardText, said: saidText)]).suffix(12)
            }
            saidIsOld = true
            heardIsOld = true
            if hasNoWork {
                if taskRunning {
                    Immersion.shared.taskFinished()
                    Savings.shared.record(tools: requestTools)
                    if !remoteSilent { Chimes.play(.done) }
                    requestTools = []
                }
                taskRunning = false
                halt.end()
                // The model can forget a key_up or mouse_up, and Cmd would stay down for the user.
                toolbox.computer.releaseAll()
            }
            if !speaks || output == .text { overlay.hideCaption(after: min(15, 3 + Double(saidText.count) * 0.05)) }
            if hangUpAfterReply { hangUpOnceQuiet() }
        case .toolCalls(let calls):
            saidIsOld = true
            heardIsOld = true
            if !taskRunning {
                taskRunning = true
                usedHands = false
                takeover.taskStarted(at: Self.now)
                requestTools = []
                if !remoteSilent { Immersion.shared.taskStarted() }
            }
            requestTools += calls.map(\.name)
            if !remoteSilent { Immersion.shared.step() }
            queue.append(calls)
            runNext()
        case .toolCallsCancelled(let ids):
            cancelledCalls.formUnion(ids)
            worker?.cancel()
            taskRunning = false
            hangUpAfterReply = false
        case .resumeHandle(let handle):
            resumeHandle = handle
        case .goAway:
            reconnectWhenIdle = true
        case .closed(let failure):
            connectionClosed(failure)
        }
    }

    // MARK: Microphone and screen

    private func heard(_ pcm: Data, _ detector: SpeechDetector) {
        if isWaiting { return wake.hear(pcm, isSound: detector.isSound) }
        guard phase == .ready || phase == .connecting else { return }
        if wasCalled { wake.hear(pcm, isSound: detector.isSound) }
        let action = gate.pass(pcm, isSound: detector.isSound)
        if phase == .ready, pending.isEmpty {
            transmit(action)
        } else if action != .nothing, action != .keepAlive, pending.count < 300 {
            // Still connecting: hold on to what the user is saying.
            pending.append(action)
        }
        if detector.isSpeech {
            lastSpeechAt = Date()
            halt.userIsSpeaking()
            // Screenshots go out only while someone talks and after actions, not
            // around the clock: cheaper, and the idle screen stays private.
            if worker == nil { sendFrameSoon() }
        }
        updateMood()
        reconnectIfDue()
    }

    private func transmit(_ action: MicGate.Action) {
        switch action {
        case .send(let chunks): chunks.forEach { client?.sendAudio($0) }
        case .endStream: client?.endAudioStream()
        case .keepAlive:
            client?.sendAudio(Data(count: 3200))
            client?.endAudioStream()
        case .nothing: break
        }
    }

    private func sendFrameSoon() {
        guard phase == .ready, !capturing, Date().timeIntervalSince(lastFrameAt) >= 1 else { return }
        Task { await sendFrame() }
    }

    private var describing: Task<Void, Never>?

    private func sendFrame() async {
        capturing = true
        defer { capturing = false }
        // A tool call that started meanwhile brings its own, newer screenshot.
        guard let frame = try? await Screen.capture(), worker == nil else { return }
        toolbox.bounds = frame.bounds
        lastFrameAt = Date()
        // The same picture again would only add tokens that every later turn pays for.
        let fingerprint = frame.fingerprint
        guard Frame.changed(fingerprint, sentFingerprint) else { return }
        sentFingerprint = fingerprint
        guard let jpeg = try? frame.jpeg() else { return }
        client?.sendFrame(jpeg)
        // Reading the controls can take a second, so the picture doesn't wait for it.
        guard let claude = client as? ClaudeClient else { return }
        describing?.cancel()
        describing = Task { [weak self] in
            guard let facts = await self?.toolbox.describe(frame), !Task.isCancelled else { return }
            claude.sendFacts(facts)
        }
    }

    // MARK: Tool calls

    private func runNext() {
        guard worker == nil, !queue.isEmpty, let client else { return }
        let calls = queue.removeFirst()
        running = calls
        worker = Task { [weak self] in
            await self?.run(calls, for: client)
            self?.running = []
            self?.worker = nil
            self?.updateMood()
            self?.runNext()
        }
        updateMood()
    }

    private func run(_ calls: [ToolCall], for client: VoiceBackend) async {
        let ids = calls.map(\.id)
        var isStopped: Bool { ids.contains { halt.reason(for: $0) != nil } }
        if !isStopped {
            onTask?()
            if calls.contains(where: { !Toolbox.handsOff.contains($0.name) }) { usedHands = true }
        }
        let began = Date()
        var responses: [ToolResponse] = []
        var lastTried: ToolCall?
        var hasFailed = false, held = false
        for call in calls {
            log.info("tool \(call.name, privacy: .public)")
            if call.name == Toolbox.done {
                responses.append(ToolResponse(id: call.id, name: call.name, body: hasFailed ? ["error": "Not done, because a step before it failed."]
                    : ["result": calls.contains { $0.name == Toolbox.setTimer } ? "Not said yet. Now confirm, with the time from the timer's result." : "ok"]))
                continue
            }
            if call.name == Toolbox.endCall {
                hangUpAfterReply = true
                quitAfterHangUp = call.args["quit"] as? Bool == true
                responses.append(ToolResponse(id: call.id, name: call.name, body: ["result": "Hanging up now. If you already said goodbye, say nothing more."]))
                continue
            }
            var body: [String: Any]
            do {
                try Task.checkCancellation()
                if halt.reason(for: call.id) != nil { throw CancellationError() }
                // It would hit whatever is there instead, like typing into the wrong app.
                if hasFailed { throw ActionError("Not done, because the step before it failed.") }
                let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
                // Looking up where the keyboard goes takes a moment, so only for a Return that could send his words.
                var sends = Toolbox.sendsDictation(call, inChat: false, heard: heardText, typed: wroteForHim)
                if !sends, Toolbox.sendsDictation(call, inChat: true, heard: heardText, typed: wroteForHim) { sends = await Toolbox.isChatInFront() }
                if !sends, Toolbox.isDictated(heardText, typed: wroteForHim) { sends = await toolbox.aimsAtSend(call) }
                if sends {
                    held = true
                    throw ActionError(Toolbox.notSent)
                }
                if ["type", "set_text", "app_keys"].contains(call.name), let text = call.args["text"] as? String { wroteForHim += " " + text }
                if lastTried != nil, Toolbox.needsALook(call, app: front) {
                    throw ActionError("Not done yet, because it sends or deletes. Check on the screen that the steps before it worked, then do this one on its own.")
                }
                try toolbox.checkAim(of: call, in: calls)
                if !Toolbox.changesNothing.contains(call.name) { lastTried = call }
                let started = Date()
                do {
                    body = try await toolbox.run(call)
                    ImprovementLog.shared.tool(call.name, seconds: Date().timeIntervalSince(started), error: nil)
                } catch {
                    ImprovementLog.shared.tool(call.name, seconds: Date().timeIntervalSince(started), error: error is CancellationError ? "cancelled" : error.localizedDescription)
                    throw error
                }
            } catch is CancellationError {
                toolbox.computer.releaseAll()
                body = ["error": "Cancelled"]
            } catch {
                body = ["error": error.localizedDescription]
                hasFailed = true
            }
            responses.append(ToolResponse(id: call.id, name: call.name, body: body))
        }

        // A finished task needs no look at the result.
        let finished = !hasFailed && calls.contains { $0.name == Toolbox.done }
        if !Task.isCancelled, !isStopped, !finished, let lastTried {
            do {
                let (frame, facts) = try await toolbox.observe(after: lastTried)
                lastFrameAt = Date()
                let elements = ((facts["elements"] as? [String]) ?? []).filter { !$0.hasPrefix("MenuBarItem") && !$0.hasPrefix("Text \"") }.count
                if Toolbox.needsPicture(after: lastTried, elements: elements, failed: hasFailed) {
                    responses[responses.count - 1].screenshot = try frame.jpeg()
                } else {
                    responses[responses.count - 1].body["picture"] = "left out: the elements list shows the screen. Call look_again if you need to see it."
                }
                if !facts.isEmpty { responses[responses.count - 1].body["screen"] = facts }
            } catch {
                responses[responses.count - 1].body["screenshot"] = "unavailable: \(error.localizedDescription)"
            }
        }

        if hasFailed, !held, !remoteSilent { Chimes.play(.failed); Immersion.shared.stepFailed() }
        defer { halt.answered(ids) }
        guard self.client === client else { return }
        var wanted = responses.filter { !cancelledCalls.contains($0.id) }
        cancelledCalls.subtract(ids)
        guard !wanted.isEmpty else { return }
        for i in wanted.indices {
            if let reason = halt.reason(for: wanted[i].id) { wanted[i].body["error"] = reason.rawValue }
        }
        // Keeps the reply in the user's language, and the request in view when a long task
        // pushes the original out of the compressed context.
        if !heardText.isEmpty { wanted[wanted.count - 1].body["user_said"] = heardText }
        log.info("took \(Date().timeIntervalSince(began), format: .fixed(precision: 2), privacy: .public) s")
        isReporting = true
        client.sendToolResponses(wanted)
        isReporting = false
        if hangUpAfterReply {
            // In case no goodbye comes.
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                guard let self, self.client === client, self.hangUpAfterReply else { return }
                self.hangUpOnceQuiet()
            }
        }
    }

    private func hangUpOnceQuiet() {
        hangUpAfterReply = false
        let current = client
        Task { [weak self] in
            while let self, self.client === current, self.audio.isPlaying { try? await Task.sleep(nanoseconds: 100_000_000) }
            guard let self, let current, self.client === current else { return }
            self.hangUp()
        }
    }

    @discardableResult
    private func interruptByUser(_ reason: Halt.Reason) -> Bool {
        guard taskRunning || audio.isPlaying else { return false }
        ImprovementLog.shared.stopped("\(reason)")
        if taskRunning {
            halt.stop(reason, calls: (running + queue.joined()).map(\.id), at: Self.now)
            worker?.cancel()
        }
        guard reason.silences else { return true }
        audio.stopPlayback()
        overlay.hideCaption()
        return true
    }

    private func updateMood() {
        overlay.level = CGFloat(audio.level)
        if phase != .ready { overlay.mood = .offline }
        else if worker != nil { overlay.mood = .working }
        else if Date().timeIntervalSince(lastSpeechAt) < 0.6 { overlay.mood = .hearing }
        else { overlay.mood = .listening }
        ScreenFX.shared.aura(phase == .ready ? mode : nil, working: worker != nil)
    }
}
