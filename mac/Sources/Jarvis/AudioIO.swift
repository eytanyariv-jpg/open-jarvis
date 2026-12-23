import AVFoundation

/// Mic in (16 kHz PCM16 mono) and Gemini's voice out (24 kHz PCM16 mono) on one engine,
/// so Apple's voice processing can cancel Jarvis's own voice out of the mic.
/// Call from the main thread; `onChunk` is delivered there too.
final class AudioIO {
    enum Purpose {
        /// Jarvis talks too, so its own voice has to be cancelled out of the mic.
        case call
        /// Only listening for the name. Nothing plays, and cancelling echo would take a fifth
        /// of a CPU core around the clock.
        case wakeWord
    }

    /// A PCM16 chunk, and what the local detector made of it.
    var onChunk: ((Data, SpeechDetector) -> Void)?

    var isPlaying: Bool { pendingBuffers > 0 || !early.isEmpty }
    /// Loudness of the last mic chunk, 0 to 1.
    var level: Float { min(1, speech.level * 12) }

    private static let voiceFormat = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)!
    /// Starting an engine with echo cancelling takes up to 1.5 s, which would freeze the app.
    private static let queue = DispatchQueue(label: "local.jarvis.mac.audio", qos: .userInitiated)

    private struct Running {
        let engine: AVAudioEngine
        /// Only for calls.
        let player: AVAudioPlayerNode?
        let echoCancelled: Bool
        /// Tells its chunks from those of an engine it replaced.
        let id: Int

        func stop() {
            engine.inputNode.removeTap(onBus: 0)
            player?.stop()
            engine.stop()
        }
    }

    private var running: Running?
    /// Counts starts and stops, so a start that was overtaken is thrown away.
    private var latest = 0
    private var isStarting = false
    /// Arrived before the engine was up.
    private var early: [Data] = []
    private var pendingBuffers = 0
    private var generation = 0
    private var configObserver: NSObjectProtocol?
    private var speech = SpeechDetector()

    /// Returns at once. What ran before keeps listening until the new engine takes over, so
    /// nothing that is said in between gets lost.
    func start(for purpose: Purpose, failed: @escaping (Error) -> Void) {
        latest += 1
        let id = latest
        isStarting = true
        let deliver = { [weak self] (pcm: Data) in DispatchQueue.main.async { self?.deliver(pcm, from: id) } }
        Self.queue.async {
            let result = Result { try Self.launch(purpose, id: id, deliver: deliver) }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.latest == id else { return (try? result.get())?.stop() ?? () }
                self.isStarting = false
                switch result {
                case .success(let new): self.take(over: new, for: purpose, failed: failed)
                case .failure(let error):
                    self.stop()
                    failed(error)
                }
            }
        }
    }

    private func take(over new: Running, for purpose: Purpose, failed: @escaping (Error) -> Void) {
        tearDown()
        running = new
        // Headphones plugged in, default device changed: the engine stops itself.
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: new.engine, queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                guard let self, let running = self.running, running.id == new.id, !self.isStarting, !running.engine.isRunning else { return }
                self.start(for: purpose, failed: failed)
            }
        }
        let waiting = early
        early = []
        waiting.forEach(play)
    }

    func stop() {
        latest += 1
        isStarting = false
        early = []
        tearDown()
    }

    private func tearDown() {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
        generation += 1
        pendingBuffers = 0
        // Letting go of echo cancelling takes a third of a second, too long to wait for here.
        if let running { DispatchQueue.global(qos: .userInitiated).async { running.stop() } }
        running = nil
    }

    // MARK: Starting, off the main thread

    private static func launch(_ purpose: Purpose, id: Int, deliver: @escaping (Data) -> Void) throws -> Running {
        guard purpose == .call else { return try launch(id: id, speaks: false, cancelsEcho: false, deliver: deliver) }
        // Some audio devices refuse voice processing. Without it the mic is
        // muted while Jarvis talks, so it can't hear itself.
        return try (try? launch(id: id, speaks: true, cancelsEcho: true, deliver: deliver))
            ?? launch(id: id, speaks: true, cancelsEcho: false, deliver: deliver)
    }

    private static func launch(id: Int, speaks: Bool, cancelsEcho: Bool, deliver: @escaping (Data) -> Void) throws -> Running {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        if cancelsEcho {
            try input.setVoiceProcessingEnabled(true)
            input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
        }
        let player = speaks ? AVAudioPlayerNode() : nil
        if let player {
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: voiceFormat)
            // Set by hand because the default connection copies the device's format, which
            // doesn't work with the voice unit and is briefly invalid after it fails.
            engine.connect(engine.mainMixerNode, to: engine.outputNode,
                           format: AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1))
        }

        guard input.outputFormat(forBus: 0).sampleRate > 0 else {
            throw NSError(domain: "Jarvis", code: 1, userInfo: [NSLocalizedDescriptionKey: "No microphone found"])
        }
        // No explicit format: right after a device change the reported one can be
        // stale, and AVAudioEngine crashes the app on a mismatch.
        let converter = MicConverter()
        input.installTap(onBus: 0, bufferSize: 4800, format: nil) { buffer, _ in
            if let pcm = converter.convert(buffer) { deliver(pcm) }
        }

        let running = Running(engine: engine, player: player, echoCancelled: cancelsEcho, id: id)
        do {
            engine.prepare()
            try engine.start()
        } catch {
            running.stop()
            throw error
        }
        player?.play()
        return running
    }

    // MARK: Mic

    private func deliver(_ pcm: Data, from id: Int) {
        guard let running, running.id == id else { return }
        let heard = !running.echoCancelled && isPlaying ? Data(count: pcm.count) : pcm
        speech.hear(heard)
        onChunk?(heard, speech)
    }

    // MARK: Playback

    func play(_ pcm: Data) {
        guard let player = running?.player, running?.engine.isRunning == true else {
            if isStarting { early.append(pcm) }
            return
        }
        let count = pcm.count / 2
        guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: Self.voiceFormat, frameCapacity: AVAudioFrameCount(count)) else { return }
        buffer.frameLength = AVAudioFrameCount(count)
        pcm.withUnsafeBytes { raw in
            for i in 0..<count {
                let sample = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))
                buffer.floatChannelData![0][i] = Float(sample) / 32768
            }
        }
        player.volume = Personality.speakingVolume(Settings.voiceVolume)
        pendingBuffers += 1
        let current = generation
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.generation == current else { return }
                self.pendingBuffers -= 1
            }
        }
    }

    func stopPlayback() {
        generation += 1
        pendingBuffers = 0
        early = []
        running?.player?.stop()
        if running?.engine.isRunning == true { running?.player?.play() }
    }
}

/// Turns whatever the mic delivers into 16 kHz PCM16 mono. Used on the tap's thread only.
private final class MicConverter: @unchecked Sendable {
    private static let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
    private var converter: AVAudioConverter?

    func convert(_ buffer: AVAudioPCMBuffer) -> Data? {
        let rate = buffer.format.sampleRate
        if converter?.inputFormat.sampleRate != rate {
            converter = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)
                .flatMap { AVAudioConverter(from: $0, to: Self.output) }
        }
        guard let converter, let source = buffer.floatChannelData, buffer.frameLength > 0,
              let mono = AVAudioPCMBuffer(pcmFormat: converter.inputFormat, frameCapacity: buffer.frameLength) else { return nil }
        // Voice processing can hand over many channels; only the first is the clean mic.
        mono.frameLength = buffer.frameLength
        let stride = buffer.stride
        for i in 0..<Int(buffer.frameLength) { mono.floatChannelData![0][i] = source[0][i * stride] }

        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * Self.output.sampleRate / rate) + 32
        guard let result = AVAudioPCMBuffer(pcmFormat: Self.output, frameCapacity: capacity) else { return nil }
        var fed = false
        var error: NSError?
        converter.convert(to: result, error: &error) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return mono
        }
        guard error == nil, result.frameLength > 0 else { return nil }
        return Data(bytes: result.int16ChannelData![0], count: Int(result.frameLength) * 2)
    }
}

/// Rough local sound detector, for any chunk length. Gemini does the real turn detection;
/// this only decides what is worth sending at all.
struct SpeechDetector {
    private(set) var level: Float = 0
    private var floor: Float = 0.005
    private var loudTime: Double = 0

    /// Anything above the room's background, so quiet speech passes too.
    private(set) var isSound = false
    /// Clearly someone talking, for at least a moment.
    private(set) var isSpeech = false

    mutating func hear(_ pcm: Data) {
        let count = pcm.count / 2
        guard count > 0 else { return }
        let sum = pcm.withUnsafeBytes { raw in
            raw.bindMemory(to: Int16.self).reduce(Float(0)) { $0 + (Float($1) / 32768) * (Float($1) / 32768) }
        }
        let duration = Double(count) / 16000
        level = (sum / Float(count)).squareRoot()
        isSound = level > max(0.0025, floor * 2)
        loudTime = level > max(0.008, floor * 3) ? loudTime + duration : 0
        isSpeech = loudTime >= 0.15
        // Pure zeros are a muted mic, not a quiet room. Learned as background, they would make
        // the room itself count as sound once the mic is back.
        guard level > 0 else { return }
        // Follow quiet at once and noise slowly, so steady noise stops counting.
        floor = level < floor ? level : floor + (level - floor) * Float(min(1, duration * 0.1))
    }
}

/// Lets sound through and keeps silence on this Mac. Live audio is billed for as long as it
/// streams, and an empty room is nobody's business.
struct MicGate {
    enum Action: Equatable { case send([Data]), endStream, keepAlive, nothing }

    /// Sent ahead of the first sound, so words don't lose their beginning.
    private static let leadIn = 0.5
    /// Seconds of quiet that end a turn. Gemini: well past the server's own end-of-turn
    /// silence, which needs to hear the pause. Claude: the Mac decides, so it can be shorter.
    var tail: Double

    init(tail: Double = 2.0) { self.tail = tail }

    static func tail(engine: Engine, mode: Mode) -> Double {
        guard engine == .claude else { return 2.0 }
        switch mode {
        case .work: return 0.7
        case .assist: return 1.1
        // Pauses to think are part of thinking out loud.
        case .brainstorm: return 2.4
        // Working a problem out takes long pauses.
        case .study: return 2.8
        }
    }
    /// The server hangs up after 120 seconds without a message.
    private static let keepAliveEvery = 60.0

    private var waiting: [Data] = []
    private var waitingTime = 0.0
    private var quietTime = 0.0
    private(set) var isOpen = false

    /// Push-to-talk: while the key is down every chunk counts as speech, so pauses never end the turn.
    var held = false
    /// The words so far stop mid-thought ("open my and"), so a short pause is not the end.
    var unfinished = false
    /// The quiet that ends a turn whose words sound unfinished. Logs showed one sentence split
    /// into several requests at the 0.7 s work-mode tail.
    static let unfinishedTail = 1.6

    /// Words a sentence rarely ends on: a pause after one is him thinking, not done.
    nonisolated static func soundsUnfinished(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasSuffix(",") || trimmed.hasSuffix("...") || trimmed.hasSuffix("…") { return true }
        guard let last = trimmed.split(whereSeparator: \.isWhitespace).last else { return false }
        let word = last.lowercased().trimmingCharacters(in: .punctuationCharacters)
        return Self.danglers.contains(word) || isJustAStart(trimmed)
    }

    /// "Tell him", "No", "What about": in the logs, a few words alone were mostly the start of a
    /// longer sentence, and each got its own answer. Commands and goodbyes are whole as they are.
    private nonisolated static func isJustAStart(_ text: String) -> Bool {
        let said = ClaudeClient.words(text).map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) }.filter { !$0.isEmpty }
        let core = said.drop { ClaudeClient.politeLead.contains($0) }
        guard !said.isEmpty, core.count <= 3, !wholeInShort.contains(said.joined(separator: " ")) else { return false }
        let isCommand = core.count >= 2 && core.first.map(ClaudeClient.commandVerbs.contains) == true
        // "How are you", "what's the time": three words can be a whole question; "what about" can't.
        let isQuestion = core.count == 3 && core.first.map { questionWords.contains($0.replacingOccurrences(of: "’", with: "'")) } == true
        return !isCommand && !isQuestion && QuickCommand.parse(text) == nil
    }

    private static let questionWords: Set<String> = [
        "how", "how's", "what", "what's", "who", "who's", "where", "where's", "when", "when's", "why", "which", "is", "are", "am", "do", "does", "did",
    ]

    private static let wholeInShort: Set<String> = [
        "stop", "cancel", "pause", "mute", "quiet", "be quiet", "thanks", "thank you", "never mind", "nevermind",
        "go to sleep", "wake up", "hang up", "bye", "goodbye", "good night", "good morning", "hello", "hi",
        "hey jarvis", "jarvis", "that's it", "that's all",
    ]

    private static let danglers: Set<String> = [
        "and", "or", "but", "so", "then", "because", "if", "when", "while", "also", "plus",
        "to", "the", "a", "an", "of", "in", "on", "for", "with", "into", "from", "at", "about", "by",
        "my", "his", "her", "their", "our", "your", "this", "that", "these", "those",
        "um", "uh", "like", "and then", "can", "could", "should", "would", "please", "is", "are",
    ]

    /// The key came up: the turn ends now instead of after the quiet tail.
    mutating func release() -> Action {
        guard isOpen else { return .nothing }
        isOpen = false
        quietTime = 0
        unfinished = false
        return .endStream
    }

    mutating func pass(_ chunk: Data, isSound: Bool) -> Action {
        let isSound = isSound || held
        let duration = Double(chunk.count / 2) / 16000
        quietTime = isSound ? 0 : quietTime + duration
        if isOpen {
            let needed = unfinished ? max(tail, Self.unfinishedTail) : tail
            guard quietTime >= needed - 0.001 else { return .send([chunk]) }
            isOpen = false
            quietTime = 0
            unfinished = false
            return .endStream
        }
        waiting.append(chunk)
        waitingTime += duration
        while waitingTime > Self.leadIn, waiting.count > 1 {
            waitingTime -= Double(waiting.removeFirst().count / 2) / 16000
        }
        if isSound {
            defer { waiting = []; waitingTime = 0 }
            isOpen = true
            return .send(waiting)
        }
        if quietTime >= Self.keepAliveEvery {
            quietTime = 0
            return .keepAlive
        }
        return .nothing
    }
}
