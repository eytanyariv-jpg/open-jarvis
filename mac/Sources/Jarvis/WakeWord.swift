import AVFoundation
import Speech
import os

/// Waits for "Hey Jarvis" while the call is disconnected. Runs entirely on this Mac: it uses
/// Apple's on-device recognition and has no online fallback.
@MainActor
final class WakeListener {
    /// What the user calls the assistant. Picked by testing: the recognizer gets it right in
    /// Indian, British and American voices, and everyday Hindi or English doesn't trigger it.
    nonisolated static let name = "Jarvis"

    /// Called with the audio from the wake phrase on, so that a request made in the same
    /// breath isn't lost.
    var onWake: (([Data]) -> Void)?
    /// Handed to the call on waking, because the user may still be talking.
    private(set) var gate = MicGate()
    /// Whether anything was said after the name. Keeps up for as long as `hear` is called.
    private(set) var heardMore = false
    private var isAwake = false

    private let recognizer: SFSpeechRecognizer? = {
        let locales = Locale.current.region?.identifier == "IN" ? ["en-IN", "en-US"] : ["en-US", "en-IN"]
        return locales.lazy.compactMap { SFSpeechRecognizer(locale: Locale(identifier: $0)) }.first { $0.supportsOnDeviceRecognition }
    }()
    private var attempt: Attempt?
    /// Already at the end of their sound, but the recognizer still owes an answer. On a busy
    /// Mac it can take longer than the pause that ended them.
    private var finishing: [Attempt] = []
    private var lastFailure = -Double.infinity
    private let log = Logger(subsystem: "local.jarvis.mac", category: "wake word")

    // MARK: Permission

    static var isDenied: Bool { [.denied, .restricted].contains(SFSpeechRecognizer.authorizationStatus()) }
    var isUsable: Bool { recognizer != nil && SFSpeechRecognizer.authorizationStatus() == .authorized }

    static func askPermission(then done: @escaping @MainActor () -> Void) {
        SFSpeechRecognizer.requestAuthorization { _ in DispatchQueue.main.async { done() } }
    }

    // MARK: Listening

    func hear(_ chunk: Data, isSound: Bool) {
        switch gate.pass(chunk, isSound: isSound) {
        case .send(let chunks):
            let current = attempt ?? begin()
            for chunk in chunks { current?.add(chunk, isSound: isSound) }
            // Long stretches of talk or television: start over now and then, with a
            // second of overlap in case the name falls on the seam.
            if let current, current.seconds > 15 {
                finishAttempt()
                let next = begin()
                for chunk in current.audio.suffix(10) { next?.add(chunk, isSound: true) }
            }
        case .endStream:
            finishAttempt()
        case .keepAlive, .nothing:
            break
        }
    }

    private func finishAttempt() {
        guard let attempt else { return }
        attempt.finish()
        finishing.append(attempt)
        self.attempt = nil
    }

    func reset() {
        (finishing + [attempt].compactMap { $0 }).forEach { $0.cancel() }
        (attempt, finishing) = (nil, [])
        gate = MicGate()
        (isAwake, heardMore) = (false, false)
    }

    private func begin() -> Attempt? {
        guard let recognizer, isUsable, ProcessInfo.processInfo.systemUptime - lastFailure > 1 else { return nil }
        let new = Attempt()
        new.task = recognizer.recognitionTask(with: new.request) { [weak self, weak new] result, error in
            // Every guess counts, not only the likeliest.
            let texts = result?.transcriptions.map(\.formattedString) ?? []
            MainActor.assumeIsolated {
                guard let self, let new, !new.isOver else { return }
                if let error { self.failed(new, error as NSError) } else if result?.isFinal == true { self.finishing.removeAll { $0 === new } }
                guard let rest = texts.lazy.compactMap(Self.wordsAfterCall).first else { return }
                self.heardMore = !rest.isEmpty
                guard !self.isAwake else { return }
                self.isAwake = true
                self.onWake?(new.audioFromWakePhrase)
            }
        }
        attempt = new
        return new
    }

    private func failed(_ dead: Attempt, _ error: NSError) {
        finishing.removeAll { $0 === dead }
        // 1110: there was sound, but no speech in it.
        if error.code != 1110 { log.error("\(error.domain, privacy: .public) \(error.code)") }
        guard attempt === dead else { return }
        // It would go on swallowing sound. The next sound starts over.
        attempt = nil
        lastFailure = ProcessInfo.processInfo.systemUptime
    }

    /// What follows "Hey Jarvis" anywhere, or the name at the start of a sentence. Nil without it.
    nonisolated static func wordsAfterCall(in text: String) -> [String]? {
        // "Play" is what the recognizer makes of "hey" in some American voices.
        let greetings: Set = ["hey", "hi", "hello", "ok", "okay", "he", "hay", "oh", "are", "arre", "arey", "play"]
        let words = text.lowercased().split { !$0.isLetter }.map(String.init)
        // Spelled another way, it has to come right after a greeting.
        let soundsLike: Set = [name.lowercased(), "jarvy", "jarviss", "jervis", "javis"]
        guard let call = words.indices.first(where: {
            $0 == 0 ? words[$0] == name.lowercased() : soundsLike.contains(words[$0]) && greetings.contains(words[$0 - 1])
        }) else { return nil }
        // Calling twice is still only calling.
        return words[(call + 1)...].filter { !soundsLike.contains($0) && !greetings.contains($0) }
    }

    /// One stretch of sound being recognized.
    private final class Attempt {
        let request = SFSpeechAudioBufferRecognitionRequest()
        var task: SFSpeechRecognitionTask?
        private(set) var audio: [Data] = []
        private(set) var seconds = 0.0
        private(set) var isOver = false
        private var lastSound = 0.0
        private static let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!

        init() {
            request.requiresOnDeviceRecognition = true
            request.shouldReportPartialResults = true
            request.taskHint = .search
            request.contextualStrings = ["Hey \(WakeListener.name)", WakeListener.name]
        }

        func add(_ chunk: Data, isSound: Bool) {
            audio.append(chunk)
            seconds += Double(chunk.count) / 32000
            if isSound { lastSound = seconds }
            let frames = AVAudioFrameCount(chunk.count / 2)
            guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: frames) else { return }
            buffer.frameLength = frames
            chunk.withUnsafeBytes { buffer.int16ChannelData![0].update(from: $0.bindMemory(to: Int16.self).baseAddress!, count: Int(frames)) }
            request.append(buffer)
        }

        /// Whatever was said well before the name stays on this Mac.
        var audioFromWakePhrase: [Data] {
            var position = 0.0
            return audio.filter { chunk in
                position += Double(chunk.count) / 32000
                return position > lastSound - 3
            }
        }

        func finish() { request.endAudio() }

        func cancel() {
            isOver = true
            task?.cancel()
        }
    }
}
