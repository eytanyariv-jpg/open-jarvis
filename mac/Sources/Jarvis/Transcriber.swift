import AVFoundation
import AppKit
import Speech

/// Press to talk, press again to stop: the words are pasted where the cursor is, like a
/// dictation app. Jarvis doesn't act on them, but keeps them and asks whether it should.
/// Used while no call is up; during a call the call's own dictation does the listening.
@MainActor
final class Transcriber {
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var text = ""
    private var onDone: ((String) -> Void)?
    var onPartial: ((String) -> Void)?
    var isRunning: Bool { engine != nil }

    func start(onDone: @escaping (String) -> Void) throws {
        guard engine == nil else { return }
        guard SFSpeechRecognizer.authorizationStatus() == .authorized,
              let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")) else {
            throw ActionError("Turn on Speech Recognition for Jarvis in System Settings > Privacy & Security.")
        }
        let engine = AVAudioEngine()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        request.contextualStrings = ["Jarvis", "Notion"] + Settings.vocabulary
        let input = engine.inputNode
        // Without a microphone the format is empty, and a tap with that format ends the app.
        guard input.outputFormat(forBus: 0).sampleRate > 0 else { throw ActionError("No microphone found.") }
        input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buffer, _ in request.append(buffer) }
        try engine.start()
        text = ""
        self.onDone = onDone
        (self.engine, self.request) = (engine, request)
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let words = result?.bestTranscription.formattedString
            let final = result?.isFinal == true || error != nil
            DispatchQueue.main.async {
                guard let self else { return }
                if let words, !words.isEmpty { self.text = words; self.onPartial?(words) }
                if final { self.finish() }
            }
        }
    }

    func stop() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        request?.endAudio()
        // The last words can take a moment; finish() runs when they arrive, or after a second.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in self?.finish() }
    }

    private func finish() {
        guard let onDone else { return }
        self.onDone = nil
        task?.cancel()
        (task, request) = (nil, nil)
        if engine != nil { engine?.inputNode.removeTap(onBus: 0); engine?.stop(); engine = nil }
        onDone(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Puts text where the cursor is: on the clipboard, then Cmd+V into the front app.
    static func paste(_ text: String) {
        let board = NSPasteboard.general
        let saved = SavedClipboard(board)
        board.clearContents()
        board.setString(text, forType: .string)
        let ours = board.changeCount
        // Put back what the user had copied once the paste has landed.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            guard board.changeCount == ours else { return }
            saved.restore(to: board)
        }
        let source = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: down) // V
            event?.flags = .maskCommand
            event?.setIntegerValueField(.eventSourceUserData, value: Computer.eventTag)
            event?.post(tap: .cghidEventTap)
        }
    }
}
