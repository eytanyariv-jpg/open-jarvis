import AppKit
import CryptoKit
import SwiftUI
import Testing
@testable import Jarvis

@Suite struct KeysTests {
    @Test func parsesCombos() throws {
        #expect(try Keys.parse("cmd+shift+t") == .init(modifiers: ["cmd", "shift"], key: "t"))
        #expect(try Keys.parse("Enter") == .init(key: "enter"))
        #expect(try Keys.parse("Page Down") == .init(key: "pagedown"))
        #expect(try Keys.parse("cmd++") == .init(modifiers: ["cmd", "shift"], key: "="))
        #expect(try Keys.parse("cmd+plus") == .init(modifiers: ["cmd", "shift"], key: "="))
        #expect(try Keys.parse("shift") == .init(modifiers: ["shift"]))
        #expect(throws: ActionError.self) { try Keys.parse("hyper+q") }
        #expect(throws: ActionError.self) { try Keys.parse("a+b") }
        #expect(throws: ActionError.self) { try Keys.parse("") }
    }
}

@Suite struct KeyNameTests {
    /// Or "key_up command" would leave a key held that "key_down cmd" pressed.
    @Test func everyKeyHasOneName() throws {
        for (one, other) in [("command", "cmd"), ("control+c", "ctrl+c"), ("alt+tab", "option+tab"), ("return", "enter"), ("delete", "backspace"),
                             ("esc", "escape"), ("space bar", "space"), ("arrow_up", "up"), ("cmd+minus", "cmd+-")] {
            #expect(try Keys.parse(one) == Keys.parse(other), "\(one)")
        }
        #expect(Set(Keys.codes.values).count == Keys.codes.count)
        #expect(Keys.stroke(for: " ")?.code == 49)
    }
}

/// Without these flags macOS ignores Ctrl+arrow and F11, and there is no way out of a full screen app.
@Suite struct SystemShortcutTests {
    @Test func arrowsAndFunctionKeysCarryWhatAKeyboardSends() {
        for key in ["left", "right", "up", "down"] {
            #expect(Keys.hardwareFlags(for: Keys.codes[key]!) == [.maskSecondaryFn, .maskNumericPad], "\(key)")
        }
        for key in (1...12).map({ "f\($0)" }) + ["home", "end", "pageup", "pagedown", "forwarddelete"] {
            #expect(Keys.hardwareFlags(for: Keys.codes[key]!) == .maskSecondaryFn, "\(key)")
        }
        for key in ["a", " ", "enter", "backspace", "escape", "tab", "1"] {
            #expect(Keys.hardwareFlags(for: Keys.codes[key]!).isEmpty, "\(key)")
        }
    }
}

@Suite struct TakeoverTests {
    private func moves(x: Double, y: Double, _ now: Double, _ mouse: inout Takeover) -> Bool { mouse.moved(x: x, y: y, at: now) }

    @Test func reachingForTheMouseCountsAndANudgeDoesNot() {
        var nudge = Takeover()
        nudge.taskStarted(at: 10)
        #expect(moves(x: 6, y: 3, 11, &nudge) == false)
        #expect(moves(x: 6, y: 3, 11.05, &nudge) == false)
        // Jitter back and forth never adds up.
        for i in 0..<500 { #expect(moves(x: i % 2 == 0 ? 3 : -3, y: 0, 12 + Double(i) * 0.01, &nudge) == false) }

        var reach = Takeover()
        reach.taskStarted(at: 10)
        let took = (0..<10).map { reach.moved(x: 10, y: 0, at: 11 + Double($0) * 0.02) }
        #expect(took == [false, false, false, true, true, true, true, true, true, true])
    }

    @Test func movingWhileAskingIsNotTakingOver() {
        var mouse = Takeover()
        _ = mouse.moved(x: 30, y: 0, at: 9.9)
        mouse.taskStarted(at: 10)
        for i in 0..<45 { #expect(moves(x: 10, y: 0, 10 + Double(i) * 0.02, &mouse) == false) }
        // Still going a second later: they mean it.
        let took = (0..<10).map { mouse.moved(x: 10, y: 0, at: 11.01 + Double($0) * 0.02) }
        #expect(took.contains(true))
    }

    @Test func explainingLeavesTheMouseToTheUser() {
        func possible(hands: Bool = true, working: Bool = false, talking: Bool = false) -> Bool {
            Takeover.isPossible(usedHands: hands, isWorking: working, isTalking: talking)
        }
        #expect(possible(working: true))
        #expect(possible()) // thinking about the next step
        #expect(possible(working: true, talking: true))
        #expect(!possible(talking: true)) // the spoken answer at the end
        #expect(!possible(hands: false, working: true)) // "where is the export button?"
    }
}

@Suite struct HaltTests {
    @Test func aLateTranscriptDoesNotRestartAStoppedTask() {
        var halt = Halt()
        halt.stop(.escape, calls: ["1", "2"], at: 10)
        halt.heardWords(at: 10.8) // the end of the request, transcribed late
        #expect(halt.reason == .escape)
        #expect(halt.reason(for: "3") == .escape)
    }

    @Test func aNewRequestEndsTheStopButNotForTheOldCalls() {
        var halt = Halt()
        halt.stop(.mouse, calls: ["1", "2"], at: 10)
        halt.userIsSpeaking()
        halt.heardWords(at: 11)
        #expect(halt.reason == nil)
        #expect(halt.reason(for: "1") == .mouse)
        #expect(halt.reason(for: "2") == .mouse)
        #expect(halt.reason(for: "3") == nil)
        halt.answered(["1"])
        #expect(halt.reason(for: "1") == nil)

        // Too quiet for the mic's speech detector, but long after the stop.
        halt.stop(.escape, calls: [], at: 20)
        halt.heardWords(at: 24)
        #expect(halt.reason == nil)
    }

    @Test func onlyEscCutsOffTheVoice() {
        #expect(Halt.Reason.escape.silences)
        #expect(!Halt.Reason.mouse.silences)
        #expect(!Halt.Reason.typing.silences)
    }

    @Test func speechBeforeTheStopDoesNotCount() {
        var halt = Halt()
        halt.userIsSpeaking()
        halt.stop(.escape, calls: [], at: 10)
        halt.heardWords(at: 10.5)
        #expect(halt.reason == .escape)
    }
}

@Suite struct SettlingTests {
    private func picture(_ shade: UInt8) -> [UInt8] { Array(repeating: shade, count: 48 * 30) }

    /// When waiting ends, for what a glimpse every 50 ms would show.
    private func end(quiet: Double = 0.25, limit: Double = 0.7, _ screen: (Double) -> UInt8) -> Double {
        var settling = Settling(quiet: quiet, limit: limit, before: picture(0))
        for step in 1...100 {
            let time = Double(step) * 0.05
            if settling.isDone(picture(screen(time)), at: time) { return time }
        }
        return .infinity
    }

    @Test func waitsOnlyAsLongAsTheScreenNeeds() {
        #expect(abs(end { $0 < 0.1 ? 0 : 100 } - 0.35) < 0.06) // reacts at once
        #expect(abs(end { _ in 0 } - 0.7) < 0.01)                // nothing happens: the old fixed wait
        #expect(abs(end { UInt8($0 * 1000 / 5) } - 0.7) < 0.01)  // never stops moving
        #expect(abs(end { $0 < 0.1 ? 0 : $0 < 0.3 ? 100 : 200 } - 0.55) < 0.06) // a second change starts over
    }

    @MainActor @Test func returnGetsTimeToLoadAPage() {
        func wait(_ name: String, _ args: [String: Any] = [:]) -> (quiet: Double, limit: Double) { Toolbox.settling(after: ToolCall(id: "1", name: name, args: args)) }
        let typed = wait("type", ["text": "lo-fi", "press_enter": true])
        #expect(typed == wait("press_key", ["key": "Return"]) && typed == wait("hotkey", ["keys": "cmd+enter"]))
        #expect(wait("type", ["text": "lo-fi"]) == (0.2, 0.7))
        #expect(wait("press_key", ["key": "tab"]) == (0.2, 0.7))
        // The suggestions close at once and the page follows half a second later.
        #expect(end(quiet: typed.quiet, limit: typed.limit) { $0 < 0.1 ? 0 : $0 < 0.45 ? 100 : 200 } > 0.8)
    }
}

@Suite struct TypingTests {
    @Test func findsTheRealKeyBehindACharacter() throws {
        let star = try #require(Keys.stroke(for: "*")), capital = try #require(Keys.stroke(for: "Q")), four = try #require(Keys.stroke(for: "4"))
        #expect(star.code == 28 && star.shift)
        #expect(capital.code == 12 && capital.shift)
        #expect(four.code == 21 && !four.shift)
        #expect(Keys.stroke(for: "न") == nil)
        #expect(Keys.stroke(for: "👋") == nil)
    }
}

@Suite struct ScreenTests {
    /// The fallback for apps without accessible controls has to place text correctly.
    @Test func readsTextWithItsPosition() throws {
        let image = NSImage(size: NSSize(width: 1000, height: 600), flipped: true) { rect in
            NSColor.white.setFill(); rect.fill()
            ("Submit order" as NSString).draw(at: NSPoint(x: 700, y: 480), withAttributes: [.font: NSFont.systemFont(ofSize: 30), .foregroundColor: NSColor.black])
            return true
        }
        let cgImage = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let found = Frame(bounds: .zero, image: cgImage).readText()
        let button = try #require(found.first { $0.label.contains("Submit") })
        #expect((750...850).contains(button.x) && (800...870).contains(button.y))
    }

    /// Corners are where rounding and clamping go wrong.
    @Test func reachesEveryCornerAndEdge() {
        for bounds in [CGRect(x: 0, y: 0, width: 1440, height: 900), CGRect(x: -1920, y: 200, width: 1920, height: 1080), CGRect(x: 1440, y: -300, width: 2560, height: 1440)] {
            for dx in [0, 1, 12, bounds.width / 2, bounds.width - 12, bounds.width - 1] {
                for dy in [0, 1, 12, bounds.height / 2, bounds.height - 12, bounds.height - 1] {
                    let real = CGPoint(x: bounds.minX + dx, y: bounds.minY + dy)
                    let seen = Screen.toNormalized(real, in: bounds)
                    let back = Screen.toScreen(x: Double(seen.x), y: Double(seen.y), in: bounds)
                    #expect(abs(back.x - real.x) <= 2 && abs(back.y - real.y) <= 2, "\(real) came back as \(back)")
                    #expect(bounds.contains(back))
                }
            }
            // The model sometimes counts to 1000.
            #expect(Screen.toScreen(x: 1000, y: 1000, in: bounds) == CGPoint(x: bounds.maxX - 1, y: bounds.maxY - 1))
        }
    }

    @Test func staysOutOfHotCornersOnly() {
        let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
        func moved(_ x: CGFloat, _ y: CGFloat) -> CGPoint { Screen.avoidingHotCorner(CGPoint(x: x, y: y), in: bounds) }
        #expect(moved(0, 0) == CGPoint(x: 5, y: 5) && moved(1439, 899) == CGPoint(x: 1434, y: 894))
        #expect(moved(1439, 0) == CGPoint(x: 1434, y: 5) && moved(2, 899) == CGPoint(x: 5, y: 894))
        // Edges, where a hidden Dock or menu bar waits, and anything else stay as they are.
        for (x, y) in [(720, 0), (720, 899), (0, 450), (1439, 450), (14, 14), (1426, 886), (700, 300)] as [(CGFloat, CGFloat)] { #expect(moved(x, y) == CGPoint(x: x, y: y)) }
    }

    @Test func mapsCoordinatesOnASecondDisplay() {
        let bounds = CGRect(x: -1920, y: 100, width: 1920, height: 1080)
        #expect(Screen.toScreen(x: 0, y: 0, in: bounds) == CGPoint(x: -1920, y: 100))
        #expect(Screen.toScreen(x: 999, y: 5000, in: bounds) == CGPoint(x: -1, y: 1179))
        let n = Screen.toNormalized(Screen.toScreen(x: 412, y: 733, in: bounds), in: bounds)
        #expect(n == (412, 733))
    }
}

@Suite struct LiveTests {
    /// Screenshots sent any other way during a tool call never reach the model.
    @Test func screenshotTravelsInsideTheToolResponse() throws {
        let json = ToolResponse(id: "1", name: "click", body: ["result": "done"], screenshot: Data([1, 2, 3])).json
        let part = try #require((json["parts"] as? [[String: Any]])?.first?["inlineData"] as? [String: String])
        #expect(part == ["mimeType": "image/jpeg", "data": "AQID"])
        #expect(ToolResponse(id: "1", name: "click", body: [:]).json["parts"] == nil)
    }

    @MainActor @Test func setupIsValidJSON() throws {
        let setup = LiveClient.setupMessage(output: .audio, voice: .charon, tools: Toolbox.declarations, resumeHandle: nil)
        #expect(JSONSerialization.isValidJSONObject(setup))
        let body = try #require(setup["setup"] as? [String: Any])
        #expect(body["model"] as? String == "models/gemini-4-live")
        #expect((body["sessionResumption"] as? [String: String])?.isEmpty == true)
    }

    @Test func parsesSeveralPartsInOneMessage() throws {
        let json = """
        {"serverContent": {"modelTurn": {"parts": [{"inlineData": {"data": "AAAA"}}, {"inlineData": {"data": "AAAA"}}]},
                           "outputTranscription": {"text": "ok"}, "turnComplete": true},
         "toolCall": {"functionCalls": [{"id": "1", "name": "click", "args": {"x": 5, "y": 6}}]}}
        """
        let message = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let events = LiveClient.parse(message)
        #expect(events.count == 5)
        guard case .toolCalls(let calls) = events[4] else { Issue.record("no tool call"); return }
        #expect(calls[0].args["x"] as? Double == 5)
    }

    /// Talks to the real endpoint: a made-up key must come back as "invalid key".
    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["JARVIS_LIVE_TESTS"] == "1"), .timeLimit(.minutes(1)))
    func realServerRejectsABadKey() async {
        let client = LiveClient()
        let failure: LiveFailure = await withCheckedContinuation { done in
            client.onEvent = { if case .closed(let failure) = $0 { done.resume(returning: failure) } }
            client.connect(apiKey: "not-a-real-key", output: .audio, voice: .charon, tools: Toolbox.declarations, resumeHandle: nil)
        }
        #expect(failure.kind == .invalidKey)
    }

    @MainActor @Test func modalityFollowsTheRequest() throws {
        func parts(_ output: OutputModality) throws -> (modalities: [String]?, hasVoice: Bool, hasTranscript: Bool) {
            let setup = try #require(LiveClient.setupMessage(output: output, voice: .kore, tools: [], resumeHandle: nil)["setup"] as? [String: Any])
            let generation = try #require(setup["generationConfig"] as? [String: Any])
            return (generation["responseModalities"] as? [String], generation["speechConfig"] != nil, setup["outputAudioTranscription"] != nil)
        }
        let json = String(data: try JSONSerialization.data(withJSONObject: LiveClient.setupMessage(output: .audio, voice: .kore, tools: [], resumeHandle: nil)), encoding: .utf8)
        #expect(json?.contains(#""voiceName":"Kore""#) == true)
        #expect(try parts(.audio) == (["AUDIO"], true, true))
        #expect(try parts(.text) == (["TEXT"], false, false))
        let events = LiveClient.parse(["serverContent": ["modelTurn": ["parts": [["text": "hi"], ["text": "hm", "thought": true]]]]])
        #expect(events.count == 1)
    }

    @Test func historyKeepsRolesAndAsksForNothing() throws {
        let message = LiveClient.historyMessage([Exchange(heard: "hi", said: "hello"), Exchange(heard: "", said: "still here")])
        let content = try #require(message["clientContent"] as? [String: Any])
        #expect(content["turnComplete"] as? Bool == false)
        #expect((content["turns"] as? [[String: Any]])?.map { $0["role"] as? String } == ["user", "model", "model"])
    }

    @Test func classifiesFailures() {
        #expect(LiveFailure.classify("Your prepayment credits are depleted. Please go to AI Studio at") == .billing)
        #expect(LiveFailure.classify("The requested combination of response modalities (TEXT) is not supported by the model.") == .modalityRefused)
        #expect(LiveFailure.classify("API key not valid. Please pass a valid API key.") == .invalidKey)
        #expect(LiveFailure.classify("You exceeded your current quota") == .billing)
        #expect(LiveFailure.classify("") == .unknown)
    }
}

@MainActor @Suite struct ToolboxTests {
    /// Every declared tool must have code behind it. Empty arguments make the ones
    /// that act fail before touching the mouse or keyboard.
    @Test func everyToolNeedingArgumentsIsHandled() async {
        let toolbox = Toolbox(overlay: Overlay())
        for function in Toolbox.functions {
            let name = function["name"] as! String
            guard let parameters = function["parameters"] as? [String: Any], parameters["required"] != nil, name != "wait" else { continue }
            do {
                _ = try await toolbox.run(ToolCall(id: "1", name: name, args: [:]))
                Issue.record("\(name) ran without its required arguments")
            } catch {
                #expect(!error.localizedDescription.contains("no tool called"), "\(name) is not handled")
            }
        }
    }

    @Test func opensOnlyWebLinks() {
        for bad in ["file:///etc/passwd", "javascript:alert(1)", "ssh://host", "https://"] {
            #expect(throws: ActionError.self) { try Computer().openURL(bad) }
        }
    }

    @Test func findsApps() {
        #expect(Computer.findApp("Notes")?.lastPathComponent == "Notes.app")
        #expect(Computer.findApp("finder")?.lastPathComponent == "Finder.app")
        #expect(Computer.findApp("safari") != nil)
        #expect(Computer.findApp("no such app at all") == nil)
    }

    @Test func thePointerKeepsUpWhenFramesAreDropped() {
        /// What is left of the distance after a tenth of a second, at a given frame rate.
        func left(fps: Double) -> Double { (0..<Int(fps / 10)).reduce(1.0) { rest, _ in rest * (1 - Overlay.catchUp(after: 1 / fps)) } }
        #expect(left(fps: 60) < 0.03)
        #expect(abs(left(fps: 60) - left(fps: 20)) < 0.01)
    }

    @Test func captionKeepsTheLatestWords() {
        let text = (0..<200).map { "word\($0)" }.joined(separator: " ")
        let tail = Overlay.tail(text)
        #expect(tail.hasPrefix("…word") && tail.hasSuffix("word199") && tail.count <= 281)
    }
}

@Suite struct SpeechTests {
    private func tone(_ amplitude: Double) -> Data {
        var data = Data()
        for i in 0..<1600 { withUnsafeBytes(of: Int16(sin(Double(i) * 0.2) * amplitude * 32767).littleEndian) { data.append(contentsOf: $0) } }
        return data
    }

    @Test func noticesSpeechOverSilence() {
        var detector = SpeechDetector()
        func hears(_ amplitude: Double) -> Bool { detector.hear(tone(amplitude)); return detector.isSpeech }
        for _ in 0..<20 { #expect(hears(0.001) == false) }
        _ = hears(0.2)
        #expect(hears(0.2))
        #expect(hears(0.001) == false)
    }
}

@Suite struct WakeWordTests {
    @Test func wakesOnlyWhenCalled() {
        for call in ["Hey Jarvis", "hey jarvis YouTube kholo", "Jarvis open Safari", "so anyway hey Jarvis what is this", "Arre Jarvis suno", "Hey Jervis"] {
            #expect(WakeListener.wordsAfterCall(in: call) != nil, "\(call)")
        }
        for other in ["Hey you know what let us order food", "Are June mein chalte hain", "I read about Jarvis", "play some music", "hey", "", "Jervis is a name", "Hi John", "Do you know", "Hey Jar", "Hey Jarred kal milte hain"] {
            #expect(WakeListener.wordsAfterCall(in: other) == nil, "\(other)")
        }
    }

    /// The name alone gets a plain "Yes?", a request goes to Gemini as it was spoken.
    @Test func tellsACallFromARequest() {
        for only in ["Hey Jarvis", "hey jarvis hey jarvis", "Jarvis"] { #expect(WakeListener.wordsAfterCall(in: only) == [], "\(only)") }
        #expect(WakeListener.wordsAfterCall(in: "Hey Jarvis YouTube kholo") == ["youtube", "kholo"])
    }
}

@Suite struct MicGateTests {
    private let chunk = Data(count: 3200) // 100 ms

    @Test func sendsSoundWithItsLeadInAndStopsAfterSilence() {
        var gate = MicGate()
        for _ in 0..<50 { #expect(isNothing(&gate, sound: false)) }
        guard case .send(let first) = gate.pass(chunk, isSound: true) else { Issue.record("sound was dropped"); return }
        #expect(first.count == 5)
        // A pause inside a sentence stays open.
        for _ in 0..<15 { #expect(sends(&gate, sound: false)) }
        #expect(sends(&gate, sound: true))
        for _ in 0..<19 { #expect(sends(&gate, sound: false)) }
        let end = gate.pass(chunk, isSound: false)
        #expect(end == .endStream)
        #expect(isNothing(&gate, sound: false))
    }

    @Test func startsEarlyOnlyOnClearCommands() {
        #expect(ClaudeClient.startsEarly("open my messages"))
        #expect(ClaudeClient.startsEarly("can you open my messages"))
        #expect(ClaudeClient.startsEarly("and then play some jazz"))
        #expect(!ClaudeClient.startsEarly("I think we should"))
        #expect(!ClaudeClient.startsEarly("open my messages and"))
        #expect(!ClaudeClient.startsEarly("text Sam I'll be late"))
        #expect(!ClaudeClient.startsEarly("and reply to Sam"))
    }

    /// Pieces of real sentences that each got their own answer, and whole short ones.
    @Test func aFewWordsAreUsuallyTheStart() {
        for piece in ["Tell him", "that we build", "What about", "No", "Can you?", "Can you tell me", "How much?", "All right"] {
            #expect(MicGate.soundsUnfinished(piece), "\(piece)")
        }
        for whole in ["Stop", "Go to sleep", "Thank you.", "Never mind", "Open Notes", "Can you open Notes", "What time is it now", "Put it on my schedule", "Hey how's it going", "How are you?", "What’s the time"] {
            #expect(!MicGate.soundsUnfinished(whole), "\(whole)")
        }
    }

    @Test func waitsLongerWhenTheWordsSoundUnfinished() {
        var gate = MicGate(tail: 0.7)
        gate.unfinished = true
        _ = gate.pass(chunk, isSound: true)
        // 0.7 s of quiet would end a finished sentence; after "open my and" it keeps listening.
        for _ in 0..<15 { #expect(sends(&gate, sound: false)) }
        #expect(gate.pass(chunk, isSound: false) == .endStream)
        #expect(!gate.unfinished)
        #expect(MicGate.soundsUnfinished("open my messages and"))
        #expect(MicGate.soundsUnfinished("send it to,"))
        #expect(!MicGate.soundsUnfinished("open my messages"))
        #expect(!MicGate.soundsUnfinished(""))
    }

    @Test func claudeEndsTurnsSoonerExceptWhenBrainstorming() {
        #expect(MicGate.tail(engine: .gemini, mode: .work) == 2.0)
        #expect(MicGate.tail(engine: .claude, mode: .work) < MicGate.tail(engine: .claude, mode: .assist))
        #expect(MicGate.tail(engine: .claude, mode: .brainstorm) > 1.5)
        var gate = MicGate(tail: 0.8)
        _ = gate.pass(chunk, isSound: true)
        for _ in 0..<7 { #expect(sends(&gate, sound: false)) }
        #expect(gate.pass(chunk, isSound: false) == .endStream)
    }

    @Test func keepsAnIdleSessionAlive() {
        var gate = MicGate()
        let actions = (0..<1500).map { _ in gate.pass(chunk, isSound: false) }
        #expect(actions.filter { $0 == .keepAlive }.count == 2)
        #expect(actions.filter { $0 != .keepAlive && $0 != .nothing }.isEmpty)
    }

    private func sends(_ gate: inout MicGate, sound: Bool) -> Bool { if case .send = gate.pass(chunk, isSound: sound) { return true } else { return false } }
    private func isNothing(_ gate: inout MicGate, sound: Bool) -> Bool { gate.pass(chunk, isSound: sound) == .nothing }
}

// Screen capture and the frontmost app are real user data, even in a disposable profile.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["JARVIS_MACHINE_TESTS"] == "1"))
struct LiveMachineTests {
    /// Needs Screen Recording for the app running the tests.
    @Test(.enabled(if: CGPreflightScreenCaptureAccess())) func capturesTheScreen() async throws {
        let frame = try await Screen.capture()
        let image = try #require(NSBitmapImageRep(data: frame.jpeg()))
        #expect(max(image.pixelsWide, image.pixelsHigh) <= 1536)
        #expect(abs(Double(image.pixelsWide) / Double(image.pixelsHigh) - frame.bounds.width / frame.bounds.height) < 0.01)
    }

    /// One comes before every action, so it has to be quick.
    @Test(.enabled(if: CGPreflightScreenCaptureAccess())) func glimpsesAreCheap() async throws {
        let first = try #require(await Screen.glimpse())
        #expect(first.count == 48 * 30)
        let start = Date()
        _ = await Screen.glimpse()
        #expect(Date().timeIntervalSince(start) < 0.5)
    }

    @Test(.enabled(if: AXIsProcessTrusted())) func readsElementsOfTheFrontApp() throws {
        let app = try #require(NSWorkspace.shared.frontmostApplication)
        let start = Date()
        let found = UIElements.read(pid: app.processIdentifier, in: CGDisplayBounds(CGMainDisplayID()))
        #expect(Date().timeIntervalSince(start) < 4)
        print("elements found:", found.count)
        #expect(found.allSatisfy { (0...999).contains($0.x) && (0...999).contains($0.y) })
    }
}

@Suite struct JarvisLinkTests {
    @Test func readsTheReplyAfterLogLines() throws {
        let output = "connecting to server\n{\"threadId\":\"t1\",\"status\":\"completed\",\"reply\":\"Sent 3 follow-ups.\",\"error\":null}\n"
        let reply = try JarvisLink.reply(fromSendOutput: output)
        #expect(reply.status == "completed")
        #expect(reply.text == "Sent 3 follow-ups.")
    }

    @Test func fallsBackToTheErrorText() throws {
        let reply = try JarvisLink.reply(fromSendOutput: "{\"threadId\":\"t1\",\"status\":\"failed\",\"reply\":null,\"error\":\"provider offline\"}")
        #expect(reply.text == "provider offline")
    }

    @Test func refusesOutputWithoutJSON() {
        #expect(throws: ActionError.self) { try JarvisLink.reply(fromSendOutput: "t3: command not found") }
    }

    @Test func summarizesPrettyPrintedShowOutput() throws {
        let output = """
        {
          "thread": { "status": "running", "pendingRequestCount": 1 },
          "messages": [
            { "role": "user", "text": "check the pipeline" },
            { "role": "assistant", "text": "Two new replies in Warm Leads." }
          ],
          "error": null
        }
        """
        let summary = try JarvisLink.summary(fromShowOutput: output)
        #expect(summary.contains("status: running"))
        #expect(summary.contains("waiting for 1 answer"))
        #expect(summary.contains("Two new replies in Warm Leads."))
    }
}

@MainActor @Suite struct ClaudeClientTests {
    @Test func turnsGeminiDeclarationsIntoToolSchemas() {
        let names = ClaudeClient.tools.compactMap { $0["name"] as? String }
        #expect(names.contains("click"))
        #expect(names.contains("ask_jarvis"))
        #expect(names.contains(Toolbox.endCall))
        let click = ClaudeClient.tools.first { $0["name"] as? String == "click" }!
        let schema = click["input_schema"] as! [String: Any]
        #expect(schema["type"] as? String == "object")
        let x = (schema["properties"] as! [String: Any])["x"] as! [String: Any]
        #expect(x["type"] as? String == "number")
        #expect(click["behavior"] == nil)
        let desktop = ClaudeClient.tools.first { $0["name"] as? String == "show_desktop" }!
        #expect((desktop["input_schema"] as! [String: Any])["type"] as? String == "object")
    }

    @Test func sendsScreenshotsAndErrorsBackAsToolResults() {
        let ok = ClaudeClient.toolResult(ToolResponse(id: "t1", name: "click", body: ["result": "done"], screenshot: Data([1, 2, 3])))
        #expect(ok["tool_use_id"] as? String == "t1")
        #expect(ok["is_error"] == nil)
        let content = ok["content"] as! [[String: Any]]
        #expect(content.map { $0["type"] as? String } == ["text", "image"])
        let failed = ClaudeClient.toolResult(ToolResponse(id: "t2", name: "click", body: ["error": "Missing x"], screenshot: nil))
        #expect(failed["is_error"] as? Bool == true)
    }

    @Test func mapsHTTPFailures() {
        #expect(ClaudeClient.failure(status: 401, json: [:]).kind == .invalidKey)
        #expect(ClaudeClient.failure(status: 429, json: [:]).kind == .rateLimited)
        #expect(ClaudeClient.failure(status: 529, json: [:]).kind == .unavailable)
        let low = ClaudeClient.failure(status: 400, json: ["error": ["message": "Your credit balance is too low"]])
        #expect(low.kind == .billing)
        let spent = ClaudeClient.failure(status: 400, json: ["error": ["message": "You have reached your specified API usage limits. You will regain access on 2027-01-01 at 00:00 UTC."]])
        #expect(spent.needsUser)
        #expect(spent.message.contains("spending limit"))
    }

    @Test func readsTheKeyFromAnEnvFile() {
        let text = "# Jarvis\nexport OTHER=1\nANTHROPIC_API_KEY=\"sk-ant-test\"\n"
        #expect(Settings.envValue("ANTHROPIC_API_KEY", in: text) == "sk-ant-test")
        #expect(Settings.envValue("MISSING", in: text) == nil)
        #expect(Settings.anthropicKeyFromConfig(environment: ["ANTHROPIC_API_KEY": "from-env"], file: URL(fileURLWithPath: "/nonexistent")) == "from-env")
    }
}

@MainActor @Suite struct RiskyStepTests {
    @Test func sendingAndDeletingWaitForALook() {
        func waits(_ name: String, _ args: [String: Any], _ app: String) -> Bool {
            Toolbox.needsALook(ToolCall(id: "1", name: name, args: args), app: app)
        }
        let slack = "com.tinyspeck.slackmacgap", chrome = "com.google.Chrome"
        #expect(waits("type", ["text": "agents", "press_enter": true], slack))
        #expect(!waits("type", ["text": "agents", "press_enter": false], slack))
        #expect(!waits("type", ["text": "star", "press_enter": true], chrome))
        #expect(waits("press_key", ["key": "return"], slack))
        #expect(waits("press_key", ["key": "delete"], chrome))
        #expect(waits("hotkey", ["keys": "cmd+enter"], chrome))
        #expect(!waits("hotkey", ["keys": "cmd+a"], slack))
    }

    @Test func picturesOnlyWhenTheWordsAreNotEnough() {
        func pictured(_ name: String, elements: Int = 40, failed: Bool = false) -> Bool {
            Toolbox.needsPicture(after: ToolCall(id: "1", name: name, args: [:]), elements: elements, failed: failed)
        }
        #expect(!pictured("open_app"))
        #expect(!pictured("type"))
        #expect(pictured("click"))
        #expect(pictured("scroll"))
        #expect(pictured("look_again"))
        #expect(pictured("open_app", elements: 5))
        #expect(pictured("type", failed: true))
    }
}

/// Claude's side of the conversation, played from a script.
private final class FakeClaude: @unchecked Sendable {
    private let lock = NSLock()
    private var replies: [[String: Any]]
    private var asked: [String] = []
    /// What each request ended with, as text.
    var requests: [String] { lock.withLock { asked } }

    init(_ replies: [[String: Any]]) { self.replies = replies }

    static let silence: [String: Any] = ["stop_reason": "end_turn", "content": [[String: Any]]()]
    static func says(_ text: String) -> [String: Any] { ["stop_reason": "end_turn", "content": [["type": "text", "text": text]]] }
    static func uses(_ name: String, _ input: [String: Any] = [:]) -> [String: Any] {
        ["stop_reason": "tool_use", "content": [["type": "tool_use", "id": "call-\(name)", "name": name, "input": input]]]
    }

    func answer(_ body: [String: Any]) -> [String: Any] {
        let last = (body["messages"] as? [[String: Any]])?.last?["content"] as? [[String: Any]] ?? []
        return lock.withLock {
            asked.append(last.compactMap { $0["text"] as? String }.joined(separator: "\n"))
            return replies.isEmpty ? Self.silence : replies.removeFirst()
        }
    }
}

@MainActor @Suite struct MultiPartRequestTests {
    private func client(_ fake: FakeClaude) -> ClaudeClient {
        let client = ClaudeClient()
        client.speaks = false
        client.recentActivity = { nil }
        client.route = { _, _, _ in Router.Decision() }
        client.ask = { body, _, _ in fake.answer(body) }
        return client
    }

    private func until(_ done: () -> Bool) async throws {
        for _ in 0..<300 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        try #require(done())
        try await Task.sleep(for: .milliseconds(30))
    }

    private func piece(_ part: String, _ full: String, final: Bool = false, first: Bool = false) -> Heard {
        Heard(part: part, full: full, final: final, first: first, spoken: true)
    }

    /// From the log of December 16: every piece got silence, and then nothing happened.
    @Test func aSentenceThatMadeNoSenseInPiecesGoesInWhole() async throws {
        let fake = FakeClaude([FakeClaude.silence, FakeClaude.silence, FakeClaude.says("Making the title bigger.")])
        let client = client(fake)
        client.submit(piece("it looks too blocky", "it looks too blocky", first: true))
        try await until { fake.requests.count == 1 }
        client.submit(piece("and there's no big title", "it looks too blocky and there's no big title"))
        try await until { fake.requests.count == 2 }
        client.stoppedTalking()
        try await until { fake.requests.count == 3 }
        #expect(fake.requests[2].contains("All of it: \"it looks too blocky and there's no big title\""))
    }

    @Test func stoppingWhileClaudeDecidesStillGetsAnAnswer() async throws {
        let fake = FakeClaude([FakeClaude.silence, FakeClaude.says("Done.")])
        let client = client(fake)
        client.submit(piece("make it bigger", "make it bigger", first: true))
        client.stoppedTalking()
        try await until { fake.requests.count == 2 }
        #expect(fake.requests[1].contains("finished talking. All of it: \"make it bigger\""))
    }

    @Test func aPauseDoesNotLoseTheFirstHalf() async throws {
        let fake = FakeClaude([FakeClaude.silence, FakeClaude.says("On it.")])
        let client = client(fake)
        client.submit(piece("for sure I'm just adding", "for sure I'm just adding", final: true, first: true))
        try await until { fake.requests.count == 1 }
        client.submit(piece("a title at the top", "a title at the top", final: true, first: true))
        try await until { fake.requests.count == 2 }
        #expect(fake.requests[1].contains("nothing has been done about it: \"for sure I'm just adding\""))
        #expect(fake.requests[1].hasSuffix("a title at the top"))
    }

    /// "Tell him" used to get "Still waiting on the rest", and the next words were a new request.
    @Test func aQuestionAboutHalfASentenceStaysUnsaid() async throws {
        let fake = FakeClaude([FakeClaude.says("Tell him what, and to whom?"), FakeClaude.says("Drafted it.")])
        let client = client(fake)
        var said: [String] = []
        client.onEvent = { if case .outputText(let text) = $0 { said.append(text) } }
        client.submit(piece("Tell him", "Tell him", final: true, first: true))
        try await until { fake.requests.count == 1 }
        #expect(said.isEmpty)
        client.submit(piece("that we build systems for real estate", "that we build systems for real estate", final: true, first: true))
        try await until { fake.requests.count == 2 }
        #expect(fake.requests[1].contains("nothing has been done about it: \"Tell him\""))
        #expect(said == ["Drafted it."])
    }

    /// He never heard the question, so the next turn must not think it was asked.
    @Test func aQuestionOvertakenByMoreWordsWasNeverAsked() async throws {
        let fake = FakeClaude([FakeClaude.says("Who's him?"), FakeClaude.says("Who's him?")])
        let client = client(fake)
        var voiced: [String] = []
        client.speaks = true
        client.onVoice = { voiced.append($0) }
        client.submit(piece("show him that we build", "show him that we build", first: true))
        try await until { fake.requests.count == 1 }
        #expect(voiced.isEmpty)
        client.submit(piece("systems for agencies", "show him that we build systems for agencies", final: true))
        try await until { !voiced.isEmpty }
        #expect(!fake.requests[1].contains("You: Who's him?"))
        #expect(fake.requests[1].contains("nothing has been done about it: \"show him that we build\""))
        #expect(voiced == ["Who's him?"])
    }

    @Test(arguments: ["(silent)", "", "Yes?"]) func hisNameAlwaysGetsAnAnswer(reply: String) async throws {
        let client = client(FakeClaude([FakeClaude.says(reply), FakeClaude.silence]))
        var voiced: [String] = []
        client.speaks = true
        client.onVoice = { voiced.append($0) }
        client.submit(piece("Hey Jarvis.", "Hey Jarvis.", final: true, first: true))
        try await until { !voiced.isEmpty }
        #expect(voiced == ["Yes?"])
        #expect(!ClaudeClient.isJustTheName("Jarvis stop") && !ClaudeClient.isJustTheName("hey") && !ClaudeClient.isJustTheName(""))
    }

    @Test(arguments: [("anything urgent before I sleep", true), ("what's on my calendar tomorrow", false), ("anything urgent on my calendar", false)])
    func bedtimeOnlyGetsWhatIsEarly(asked: String, early: Bool) async throws {
        let client = client(FakeClaude([FakeClaude.uses("calendar", ["day": "tomorrow"])]))
        var calls: [ToolCall] = []
        client.onEvent = { if case .toolCalls(let made) = $0 { calls = made } }
        client.submit(piece(asked, asked, final: true, first: true))
        try await until { !calls.isEmpty }
        #expect((calls[0].args["early_only"] as? Bool ?? false) == early)
        #expect(calls[0].args["day"] as? String == "tomorrow")
    }

    @Test func dictationIsNeverSentUnasked() {
        let slack = "com.tinyspeck.slackmacgap", typed = "Hey team, quick heads up: the demo moved to Thursday at 2."
        func held(_ name: String, _ args: [String: Any], heard: String = "hey team quick heads up the demo moved to thursday at two", typed: String = typed, app: String = slack, page: String? = nil, field: String? = nil) -> Bool {
            Toolbox.sendsDictation(ToolCall(id: "1", name: name, args: args), inChat: Toolbox.isChat(app: app, page: page.flatMap(URL.init), window: nil, field: field), heard: heard, typed: typed)
        }
        #expect(held("press_key", ["key": "enter"]))
        #expect(held("hotkey", ["keys": "cmd+enter"], app: "com.google.Chrome"))
        #expect(held("app_keys", ["app": "Slack", "keys": "return"]))
        #expect(held("type", ["text": typed, "press_enter": true], typed: ""))
        // What he did ask to send, and Return that isn't a send.
        #expect(!held("press_key", ["key": "enter"], heard: "send hey team quick heads up the demo moved to thursday at two"))
        #expect(!held("press_key", ["key": "enter"], heard: "hey team quick heads up the demo moved to thursday at two send it"))
        #expect(!held("press_key", ["key": "enter"], heard: "send it", typed: ""))
        #expect(!held("press_key", ["key": "enter"], heard: "tell Thomas I'm running late", typed: "I'm running late"))
        #expect(!held("press_key", ["key": "enter"], heard: "find the thread with Klaus", typed: "Klaus"))
        #expect(!held("hotkey", ["keys": "shift+enter"]))
        #expect(!held("press_key", ["key": "enter"], heard: "best hvac company in houston", typed: "best hvac company in houston", app: "com.google.Chrome"))
        #expect(!held("type", ["text": typed], typed: ""))
        // The same chats in a browser.
        let chrome = "com.google.Chrome", enter = ["key": "enter"]
        for chat in ["https://app.slack.com/client/T1/C1", "https://web.whatsapp.com/", "https://www.messenger.com/t/1", "https://www.facebook.com/messages/t/1", "https://mail.google.com/chat/u/0/#chat/dm/1", "https://chat.google.com/dm/1", "https://discord.com/channels/1/2"] {
            #expect(held("press_key", enter, app: chrome, page: chat, field: "TextArea: Message general"), "\(chat)")
            #expect(!held("press_key", enter, app: chrome, page: chat, field: "TextField: Search"), "\(chat)")
            #expect(!held("press_key", enter, heard: "send hey team quick heads up the demo moved to thursday at two", app: chrome, page: chat), "\(chat)")
        }
        for other in ["https://www.google.com/search?q=slack", "https://www.facebook.com/marketplace", "https://slack.com/pricing", "https://notmessenger.com/"] {
            #expect(!held("press_key", enter, app: chrome, page: other), "\(other)")
        }
        #expect(!held("press_key", enter, field: "TextField: Search Slack"))
        // Without an address, the title decides.
        #expect(Toolbox.isChat(app: chrome, page: nil, window: "general (Channel) - Acme - Slack", field: nil))
        #expect(Toolbox.isChat(app: chrome, page: nil, window: "(2) WhatsApp", field: nil))
        #expect(Toolbox.isChat(app: chrome, page: nil, window: "Chat - me@example.com - Gmail - Google Chrome", field: nil))
        #expect(!Toolbox.isChat(app: chrome, page: nil, window: "Best Slack alternatives - Google Search", field: nil))
        #expect(!Toolbox.isChat(app: "com.apple.Notes", page: nil, window: "Slack", field: nil))
        // "send" inside what he dictates isn't an order to send it.
        #expect(held("press_key", ["key": "enter"], heard: "hi Dana I'll send the deck tomorrow", typed: "Hi Dana, I'll send the deck tomorrow."))
    }

    @Test func anAppOnlyCountsAsOpenOnceItIsInFront() async throws {
        var looks = 0, pushes = 0
        try await Computer.waitUntilInFront("Slack", tries: 6, pause: 0.001, retry: { pushes += 1 }, state: { looks += 1; return looks > 4 ? .inFront : .behind })
        #expect(looks == 5 && pushes == 1)
        await #expect(throws: ActionError.self) { try await Computer.waitUntilInFront("Slack", tries: 4, pause: 0.001, retry: {}, state: { .behind }) }
        await #expect(throws: ActionError.self) { try await Computer.waitUntilInFront("Slack", tries: 4, pause: 0.001, retry: {}, state: { .quit }) }
    }

    @Test func theReasonForAskingWhichIsLeftOut() {
        func left(_ reply: String) -> String { ClaudeClient.justTheChoice(in: reply, asked: "text Sam that I'll be late", acted: false, lookedUp: true) }
        #expect(left("Lookup found no matching Sam, but his mom is Sam Park and Messages shows Sam Lee, so I need to ask which one. Sam Lee or Sam Park?") == "Sam Lee or Sam Park?")
        for news in ["The text didn't go, so I need to ask which one. Sam Lee or Sam Park?", "Sam Lee owes 2 invoices, so I need to ask which one. Sam Lee or Sam Park?"] {
            #expect(left(news) == news)
        }
        #expect(ClaudeClient.unsaid("On it, back office is checking now.", after: "Checking now, including anything early tomorrow.", handedOff: true).isEmpty)
    }

    @Test func lookingUpANameDoesNotInterruptHim() async throws {
        let fake = FakeClaude([FakeClaude.uses("lookup", ["query": "Klaus"]), FakeClaude.says("Klaus Weber, the plumbing lead. What about him?"), FakeClaude.says("Klaus hasn't replied.")])
        let client = client(fake)
        var voiced: [String] = []
        client.speaks = true
        client.onVoice = { voiced.append($0) }
        client.onEvent = { [weak client] event in
            if case .toolCalls(let calls) = event { Task { @MainActor in client?.sendToolResponses(calls.map { ToolResponse(id: $0.id, name: $0.name, body: ["result": "Klaus Weber: lead"], screenshot: nil) }) } }
        }
        client.submit(piece("what did Klaus from", "what did Klaus from", final: true, first: true))
        try await until { fake.requests.count == 2 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(voiced.isEmpty)
        client.submit(piece("the plumbing company say", "the plumbing company say", final: true, first: true))
        try await until { !voiced.isEmpty }
        #expect(voiced == ["Klaus hasn't replied."])
        #expect(fake.requests[2].contains("what did Klaus from"))
    }

    @Test func silenceForNoiseIsNotAskedTwice() async throws {
        let fake = FakeClaude([FakeClaude.silence])
        let client = client(fake)
        client.submit(piece("so anyway mum said", "so anyway mum said", final: true, first: true))
        try await until { fake.requests.count == 1 }
        client.stoppedTalking()
        client.stoppedTalking()
        try await until { fake.requests.count >= 1 }
        #expect(fake.requests.count == 1)
    }

    @Test func wordsSaidDuringATaskJoinIt() async throws {
        let fake = FakeClaude([FakeClaude.uses("open_app", ["name": "Slack"]), FakeClaude.says("Both done."), FakeClaude.says("Sure.")])
        let client = client(fake)
        var calls = 0
        client.onEvent = { if case .toolCalls = $0 { calls += 1 } }
        client.submit(piece("get Slack up for me", "get Slack up for me", final: true, first: true))
        try await until { calls == 1 }
        client.submit(piece("and then find Sam", "and then find Sam", final: true, first: true))
        client.sendToolResponses([ToolResponse(id: "call-open_app", name: "open_app", body: ["result": "done"], screenshot: nil)])
        try await until { fake.requests.count == 2 }
        #expect(fake.requests[1].contains("While you were working they said: \"and then find Sam\""))

        // And the next request knows what was asked and done.
        client.submit(piece("what did you do", "what did you do", final: true, first: true))
        try await until { fake.requests.count == 3 }
        #expect(fake.requests[2].contains("User: get Slack up for me and then find Sam"))
        #expect(fake.requests[2].contains("Your actions: open_app Slack"))
    }

    @Test func theFirstPictureCarriesPositions() async throws {
        let fake = FakeClaude([FakeClaude.silence])
        let client = client(fake)
        client.sendFrame(Data([1]))
        client.sendFacts(["elements": ["Button \"Share\" @900,40"]])
        client.submit(piece("share it with the team", "share it with the team", final: true, first: true))
        try await until { fake.requests.count == 1 }
        #expect(fake.requests[0].contains("@900,40"))
    }
}

@Suite struct LiveSpeechTests {
    @Test func firstAndOnlyPieceGoesInAsSaid() {
        #expect(Heard(part: "open Safari", full: "open Safari", final: true, first: true).message == "open Safari")
    }

    @Test func midSentencePiecesCarryTheSentenceSoFar() {
        let piece = Heard(part: "open my text messages", full: "Hey Jarvis, open my text messages", final: false, first: true)
        #expect(piece.message.contains("still talking"))
        #expect(piece.message.contains("open my text messages"))
        let rest = Heard(part: "saying my salad was good", full: "open my texts and draft a message to Sam saying my salad was good", final: true, first: false)
        #expect(rest.message.contains("finished talking"))
        #expect(rest.message.contains("draft a message to Sam"))
    }

    @Test func piecesThatPileUpGoInAsOne() {
        let merged = Heard(part: "draft a message", full: "a draft a message", final: false, first: false)
            .merged(with: Heard(part: "to Sam", full: "a draft a message to Sam", final: true, first: false))
        #expect(merged.part == "draft a message to Sam")
        #expect(merged.final)
        #expect(merged.full.hasSuffix("to Sam"))
    }

    @Test func splitsWords() {
        #expect(ClaudeClient.words("  open  my\ntexts ") == ["open", "my", "texts"])
    }

    @Test func readsVoiceSettingsFromConfig() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("jarvis-\(UUID()).env")
        try "ELEVENLABS_API_KEY=abc\n".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(Settings.config("ELEVENLABS_API_KEY", environment: [:], file: file) == "abc")
        #expect(Settings.config("ELEVENLABS_API_KEY", environment: ["ELEVENLABS_API_KEY": "env"], file: file) == "env")
        #expect(Settings.config("ELEVENLABS_VOICE_ID", environment: [:], file: file) == nil)
    }

    @Test func asksElevenLabsForRawPCM() throws {
        let request = Speaker.elevenLabsRequest("Hello", key: "k")
        #expect(request.url?.absoluteString.contains("output_format=pcm_24000") == true)
        #expect(request.value(forHTTPHeaderField: "xi-api-key") == "k")
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        #expect(body["text"] as? String == "Hello")
    }
}

@Suite struct ToolsTests {
    @Test func readsClaudeMcpList() {
        let output = """
        Checking MCP server health…

        claude.ai Notion: https://mcp.notion.com/mcp - ✓ Connected
        inboxkit: npx -y inboxkit-mcp - ✓ Connected
        claude.ai Slack: https://mcp.slack.com/mcp - ! Needs authentication
        agent-desktop: /opt/homebrew/bin/agent-desktop mcp - ✗ Failed to connect
        """
        let servers = Tools.parse(output)
        #expect(servers.map(\.title) == ["Inboxkit", "Notion", "Agent-desktop", "Slack"])
        #expect(servers.first { $0.title == "Slack" }?.state == .needsAuth)
        #expect(servers.first { $0.title == "Agent-desktop" }?.state == .failed)
        let summary = Tools.summary(servers)
        #expect((summary["connected"] as? [String]) == ["Inboxkit", "Notion"])
    }

    @Test func ignoresNoise() {
        #expect(Tools.parse("No MCP servers configured. Use `claude mcp add`").isEmpty)
    }
}

@Suite struct ModeTests {
    @Test func understandsSpokenModes() {
        #expect(Mode(spoken: "brainstorm mode") == .brainstorm)
        #expect(Mode(spoken: "Work") == .work)
        #expect(Mode(spoken: "back to normal") == .assist)
        #expect(Mode(spoken: "purple") == nil)
    }

    @Test func everyModeHasRules() {
        for mode in Mode.allCases { #expect(Prompt.modeRules(mode).contains("MODE")) }
    }
}

@MainActor @Suite struct ActivityMemoryTests {
    @Test func skipsPrivateWindows() {
        #expect(ActivityMemory.isPrivate(app: "1Password", title: "Vault"))
        #expect(ActivityMemory.isPrivate(app: "Safari", title: "Chase Bank: Accounts"))
        #expect(ActivityMemory.isPrivate(app: "Google Chrome", title: "New Incognito Tab"))
        #expect(!ActivityMemory.isPrivate(app: "Notion", title: "Sales Pipeline"))
    }

    @Test func mergesBackToBackSpans() {
        let t = Date()
        let spans = [
            ActivityMemory.Span(app: "Notion", title: "Pipeline", start: t, end: t.addingTimeInterval(60)),
            ActivityMemory.Span(app: "Notion", title: "Pipeline", start: t.addingTimeInterval(90), end: t.addingTimeInterval(300)),
            ActivityMemory.Span(app: "Slack", title: "#agents", start: t.addingTimeInterval(310), end: t.addingTimeInterval(400)),
        ]
        let merged = ActivityMemory.merged(spans)
        #expect(merged.count == 2)
        #expect(merged[0].minutes == 5)
        #expect(ActivityMemory.line(merged[1]).contains("Slack | #agents"))
    }
}

@MainActor @Suite struct BackgroundScriptTests {
    @Test func blocksShellAndTerminal() {
        #expect(throws: ActionError.self) { try BackgroundHands.check("do shell script \"rm -rf ~\"", confirmed: true) }
        #expect(throws: ActionError.self) { try BackgroundHands.check("tell application \"Terminal\" to do script \"ls\"", confirmed: true) }
    }

    @Test func sendingNeedsConfirmation() throws {
        let send = "tell application \"Messages\" to send \"hi\" to buddy \"Sam\""
        #expect(throws: ActionError.self) { try BackgroundHands.check(send, confirmed: false) }
        try BackgroundHands.check(send, confirmed: true)
        try BackgroundHands.check("tell application \"Notes\" to make new note with properties {body:\"call Thomas\"}", confirmed: false)
    }
}

@MainActor @Suite struct TaskSheetTests {
    @Test func tracksTasksAndBackOfficeJobs() {
        let tasks = JarvisTasks()
        let voice = tasks.add(.voice, "open my messages")
        tasks.add(.backOffice, "check InboxKit replies")
        #expect(tasks.latestBackOffice != nil)
        tasks.update(tasks.latestBackOffice, state: .done, detail: "3 new replies")
        tasks.update(voice, state: .done)
        #expect(tasks.items.allSatisfy { $0.state == .done })
        tasks.add(.transcript, "call Thomas tomorrow", state: .waiting)
        tasks.clearFinished()
        #expect(tasks.items.map(\.title) == ["call Thomas tomorrow"])
    }

    @Test func notesDontGetAFiller() {
        let merged = Heard(part: "a", full: "a", final: false, first: true, filler: false)
            .merged(with: Heard(part: "b", full: "a b", final: true, first: false))
        #expect(!merged.filler)
    }

    @Test func refusesKeysToTerminal() async {
        await #expect(throws: ActionError.self) { try await BackgroundHands().keys("Terminal", combo: "return", typing: nil) }
    }
}

@Suite struct PasswordSiteTests {
    @Test func matchesOnlyTheSavedSite() {
        #expect(Passwords.sameSite("accounts.google.com", "google.com"))
        #expect(Passwords.sameSite("dashboard.stripe.com", "www.stripe.com"))
        #expect(!Passwords.sameSite("evil.vercel.app", "acme.vercel.app"))
        #expect(!Passwords.sameSite("shop.co.uk", "bank.co.uk"))
        #expect(!Passwords.sameSite("evilgoogle.com", "google.com"))
        #expect(!Passwords.sameSite("google.com.evil.io", "google.com"))
        #expect(Passwords.host("https://dashboard.stripe.com/login") == "dashboard.stripe.com")
    }
}

@Suite @MainActor struct BoardTests {
    @Test func buildsItemsFromToolArguments() throws {
        let card = try Board.item(tool: "show_card", args: ["title": "MRR", "stat": "$42K", "kind": "Stat"])
        #expect(card.content == .card(kind: "stat", body: nil, bullets: [], stat: "$42K"))
        let diagram = try Board.item(tool: "show_diagram", args: [
            "title": "Funnel", "kind": "flow",
            "nodes": [["id": "a", "label": "Ad"], ["id": "b", "label": "Call"]],
            "edges": [["from": "a", "to": "b"], ["from": "a", "to": "ghost"]],
        ])
        guard case let .diagram(kind, nodes, edges) = diagram.content else { Issue.record("not a diagram"); return }
        #expect(kind == .flow && nodes.count == 2 && edges.count == 1)
        let deck = try Board.item(tool: "show_flashcards", args: ["title": "Bio", "cards": [["front": "ATP?", "back": "Energy"]]])
        #expect(deck.content == .flashcards([.init(front: "ATP?", back: "Energy")]))
        #expect(throws: ActionError.self) { try Board.item(tool: "show_card", args: ["title": "Empty"]) }
        #expect(throws: ActionError.self) { try Board.item(tool: "show_diagram", args: ["title": "One", "nodes": [["label": "x"]]]) }
    }

    @Test func laysOutWithoutOverlap() {
        let nodes = (1...6).map { BoardItem.Node(id: "\($0)", label: "Step \($0)") }
        let edges = (1..<6).map { BoardItem.Edge(from: "\($0)", to: "\($0 + 1)") }
        for kind in [DiagramLayout.Kind.flow, .mindmap, .timeline] {
            let (positions, size) = DiagramLayout.layout(kind, nodes: nodes, edges: edges)
            #expect(positions.count == 6)
            #expect(Set(positions.values.map { "\(Int($0.x)),\(Int($0.y))" }).count == 6)
            #expect(positions.values.allSatisfy { $0.x >= 0 && $0.y >= 0 && $0.x <= size.width && $0.y <= size.height })
        }
    }

    /// Whole boxes, not just their centers: none may overlap or leave the diagram.
    @Test func boxesNeverOverlap() {
        func edges(_ pairs: [(Int, Int)]) -> [BoardItem.Edge] { pairs.map { BoardItem.Edge(from: "\($0.0)", to: "\($0.1)") } }
        let shapes: [(Int, [(Int, Int)])] = [
            (5, [(1, 2), (2, 3), (3, 4), (4, 5)]),
            (10, (1..<10).map { ($0, $0 + 1) }),
            (10, [(1, 2), (1, 3), (1, 4), (1, 5), (2, 6), (2, 7), (4, 8), (5, 9), (5, 10)]),
            (9, (2...9).map { (1, $0) }),
            (5, [(1, 2), (2, 3), (2, 4), (3, 5), (4, 2)]),
            (7, [(1, 2), (2, 3), (2, 4), (3, 5), (4, 5), (5, 6), (6, 7), (7, 1)]),
            (4, []),
            (7, [(1, 2), (2, 3), (3, 4), (4, 5), (1, 6), (6, 7)]),
            (12, (2...9).map { (1, $0) } + [(2, 10), (10, 11), (11, 12)]),
        ]
        let box = DiagramLayout.node
        for (count, pairs) in shapes {
            let nodes = (1...count).map { BoardItem.Node(id: "\($0)", label: "Step \($0)") }
            for kind in [DiagramLayout.Kind.flow, .mindmap, .timeline] {
                let (positions, size) = DiagramLayout.layout(kind, nodes: nodes, edges: edges(pairs))
                let frames = positions.values.map { CGRect(x: $0.x - box.width / 2, y: $0.y - box.height / 2, width: box.width, height: box.height) }
                #expect(frames.count == count)
                // The compact board shows 528 points across; text must stay at 80% or more.
                #expect(size.width <= 528 / 0.8, "\(kind) \(count)")
                #expect(frames.allSatisfy { CGRect(origin: .zero, size: size).contains($0) }, "\(kind) \(count)")
                for (i, frame) in frames.enumerated() { #expect(frames.dropFirst(i + 1).allSatisfy { !$0.intersects(frame) }, "\(kind) \(count)") }
            }
        }
    }

    @Test func loopsDontPushStepsApart() {
        let nodes = ["a", "b", "c"].map { BoardItem.Node(id: $0, label: $0) }
        let edges = [BoardItem.Edge(from: "a", to: "b"), BoardItem.Edge(from: "b", to: "c"), BoardItem.Edge(from: "c", to: "b")]
        #expect(DiagramLayout.backEdges(nodes, edges) == [2])
        #expect(DiagramLayout.groups(.flow, nodes: nodes, edges: edges) == ["a": 0, "b": 1, "c": 2])
    }

    @Test func refusesNodesThatShareAnId() {
        #expect(throws: ActionError.self) { try Board.item(tool: "show_diagram", args: ["title": "T", "nodes": [["id": "a", "label": "x"], ["id": "a", "label": "y"]]]) }
    }
}

@Suite @MainActor struct NotesTests {
    @Test func addsToANoteWithTheSameTitle() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("notes-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let key = SymmetricKey(size: .bits256)
        let notes = JarvisNotes(file: file, key: key)
        try notes.write(title: "Pricing ideas", text: "Tiered by locations")
        try notes.write(title: "Other", text: "x")
        try notes.write(title: "pricing ideas", text: "Annual discount")
        #expect(notes.notes.count == 2)
        #expect(notes.notes[0].text == "Tiered by locations\nAnnual discount")
        #expect(notes.search("annual").count == 1)
        #expect(JarvisNotes(file: file, key: key).notes.count == 2)
        #expect(!(try String(decoding: Data(contentsOf: file), as: UTF8.self)).contains("Tiered"))
    }
}

@Suite @MainActor struct ImprovementLogTests {
    @Test func redactsSecrets() {
        let text = ImprovementLog.redact("key sk-ant-api03-abcdefghijklmnop call +1 713 555 0123 mail a.b@acme.example card 4242 4242 4242 4242")
        #expect(!text.contains("sk-ant"))
        #expect(!text.contains("555"))
        #expect(!text.contains("@"))
        #expect(!text.contains("4242"))
        #expect(ImprovementLog.redact("open Slack and draft to Sam") == "open Slack and draft to Sam")
    }

    @Test func spotsCorrections() {
        #expect(ImprovementLog.isCorrection("No no, I said Sam Park"))
        #expect(ImprovementLog.isCorrection("that's wrong"))
        #expect(!ImprovementLog.isCorrection("open my messages"))
    }

    @Test @MainActor func writesOneLinePerEvent() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("log-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = SymmetricKey(size: .bits256)
        let log = ImprovementLog(folder: folder, key: key)
        log.request("open notes", mode: "assist")
        log.tool("open_app", seconds: 0.42, error: nil)
        log.reply("Done")
        let file = try #require(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
        #expect(!(try String(contentsOf: file, encoding: .utf8)).contains("open_app"))
        let lines = ImprovementLog.export(days: 1, folder: folder, key: key)
        #expect(lines.count == 3)
        #expect(lines[1].contains("\"tool\":\"open_app\""))
    }
}

@Suite @MainActor struct TodoTests {
    @Test func todosSurviveARestartSealed() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("todos-\(UUID()).sealed")
        defer { try? FileManager.default.removeItem(at: file) }
        let key = SymmetricKey(size: .bits256)
        let tasks = JarvisTasks(file: file, key: key)
        tasks.add(.todo, "Follow up with Marcus", state: .waiting)
        tasks.add(.voice, "open Slack")
        let again = JarvisTasks(file: file, key: key)
        #expect(again.items.map(\.title) == ["Follow up with Marcus"])
        #expect(!(try String(decoding: Data(contentsOf: file), as: UTF8.self)).contains("Marcus"))
    }
}

@Suite struct RouterTests {
    @Test func readsHaikusAnswer() {
        #expect(Router.parse(#"{"mode":"work","filler":"Pulling up Slack.","screen":true}"#) == .init(mode: .work, filler: "Pulling up Slack.", screen: true))
        #expect(Router.parse("Sure: {\"mode\": \"plan\", \"filler\": \"Ooh, let's map it.\", \"screen\": false}") == .init(mode: .brainstorm, filler: "Ooh, let's map it.", screen: false))
        #expect(Router.parse(#"{"mode":"same","filler":"Want me to?"}"#) == .init(mode: nil, filler: nil, screen: true))
        #expect(Router.parse("not json") == .init())
        #expect(Mode(spoken: "plan mode") == .brainstorm)
    }
}

@Suite @MainActor struct BoardFocusTests {
    @Test func walksThroughOneNodeAtATime() throws {
        let board = Board()
        board.add(try Board.item(tool: "show_diagram", args: [
            "title": "Cell", "kind": "mindmap",
            "nodes": [["id": "c", "label": "Cell", "icon": "atom"], ["id": "m", "label": "Mitochondria", "icon": "no.such.symbol"], ["id": "n", "label": "Nucleus"]],
            "edges": [["from": "c", "to": "m"], ["from": "c", "to": "n"]],
        ]))
        guard case let .diagram(_, nodes, edges) = board.items[0].content else { Issue.record("no diagram"); return }
        #expect(nodes[0].icon == "atom" && nodes[1].icon == nil)
        let groups = DiagramLayout.groups(.mindmap, nodes: nodes, edges: edges)
        #expect(groups["c"] == -1 && groups["m"] != groups["n"])
        #expect(try board.focus("nucleus").contains("3 of 3"))
        #expect(board.items[0].focus == "n")
        _ = try board.focus(nil)
        #expect(board.items[0].focus == nil)
        #expect(throws: ActionError.self) { try board.focus("ghost") }
    }
}

@Suite struct StopByNameTests {
    @Test func findsANewJarvis() {
        #expect(ClaudeClient.nameIndex(in: "so the funnel Jarvis stop", after: 0) == 3)
        #expect(ClaudeClient.nameIndex(in: "so the funnel Jarvis, stop", after: 4) == nil)
        #expect(ClaudeClient.nameIndex(in: "open my messages", after: 0) == nil)
        #expect(ClaudeClient.nameIndex(in: "Jarvis.", after: 0) == 0)
    }

    @Test @MainActor func slowsDownForStudying() {
        #expect(Speaker.pace(mode: .brainstorm, studying: true) < Speaker.pace(mode: .brainstorm, studying: false))
        #expect(Speaker.pace(mode: .work, studying: false) == 1.0)
    }
}

@Suite struct CalcTests {
    @Test func evaluatesLikeACalculator() throws {
        #expect(try Calc.evaluate("2 + 3 * 4") == 14)
        #expect(try Calc.evaluate("-2^2") == -4)
        #expect(try Calc.evaluate("2^3^2") == 512)
        #expect(try Calc.evaluate("(1+2)(3+4)") == 21)
        #expect(abs(try Calc.evaluate("2pi") - 2 * .pi) < 1e-12)
        #expect(abs(try Calc.evaluate("sin(30)", degrees: true) - 0.5) < 1e-12)
        #expect(try Calc.evaluate("sqrt(16) + 5!") == 124)
        #expect(try Calc.evaluate("50% * 80") == 40)
        #expect(try Calc.evaluate("log(8, 2)") == 3)
        #expect(try Calc.evaluate("ncr(5, 2)") == 10)
        #expect(try Calc.evaluate("1,000,000 / 4") == 250_000)
        #expect(try Calc.evaluate("max(1,2)") == 2)
        #expect(try Calc.evaluate("max(5,100)") == 100)
        #expect(try Calc.evaluate("max(1,000, 5)") == 1000)
        #expect(try Calc.evaluate("sqrt(1,000,000)") == 1000)
        #expect(try Calc.evaluate("12 ÷ 4 × 3") == 9)
        #expect(throws: Calc.Failure.self) { try Calc.evaluate("1/0") }
        #expect(throws: Calc.Failure.self) { try Calc.evaluate("2 +") }
        #expect(throws: Calc.Failure.self) { try Calc.evaluate("system(1)") }
        #expect(Calc.format(1234567) == "1,234,567")
        #expect(Calc.format(0.1 + 0.2) == "0.3")
    }

    @Test @MainActor func revealsAWorkedSolutionStepByStep() throws {
        let board = Board()
        board.add(try Board.item(tool: "show_steps", args: ["title": "Solve 2x + 6 = 14", "steps": [["math": "2x = 8"], ["math": "x = 4", "note": "divide by 2"]]]))
        #expect(board.items[0].focus == "1")
        #expect(try board.focusStep(2).contains("2 of 2"))
        _ = try board.focusStep(0)
        #expect(board.items[0].focus == nil)
        #expect(throws: ActionError.self) { try board.focusStep(5) }
        #expect(Mode(spoken: "study mode") == .study)
        #expect(Router.parse(#"{"mode":"study"}"#).mode == .study)
    }
}

@Suite @MainActor struct ScreenInkTests {
    @Test func drawsInTheInkWindowsOwnPoints() {
        let ink = ScreenInk()
        let display = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        ink.draw([.init(kind: .text, from: CGPoint(x: 1540, y: 100), to: .zero, text: "3x + 2 = 11", size: 34, color: .orange)], on: display, clearFirst: false)
        #expect(ink.marks.first?.from == CGPoint(x: 100, y: 100))
        ink.draw([.init(kind: .circle, from: CGPoint(x: 1500, y: 50), to: CGPoint(x: 1600, y: 150), text: nil, size: 34, color: .blue)], on: display, clearFirst: true)
        #expect(ink.marks.count == 1 && ink.marks[0].kind == .circle)
        ink.clear()
        #expect(ink.marks.isEmpty)
    }
}

@Suite struct QuickCommandTests {
    @Test func runsPlainCommandsWithoutAModel() {
        #expect(QuickCommand.parse("Open Slack.")?.name == "open_app")
        #expect(QuickCommand.parse("Jarvis, open Slack")?.args["name"] as? String == "Slack")
        #expect(QuickCommand.parse("can you launch the notes app please")?.args["name"] as? String == "Notes")
        #expect(QuickCommand.parse("go to youtube.com")?.name == "navigate")
        #expect(QuickCommand.parse("volume up")?.args["key"] as? String == "volume_up")
        #expect(QuickCommand.parse("Next song.")?.args["key"] as? String == "next_track")
        #expect(QuickCommand.parse("new tab")?.args["keys"] as? String == "cmd+t")
        #expect(QuickCommand.parse("show the desktop")?.name == "show_desktop")
        #expect(QuickCommand.parse("open the board")?.name == "show_board")
        #expect(QuickCommand.parse("open slack")?.id.hasPrefix("local-") == true)
    }

    @Test func leavesAnythingThatNeedsJudgmentToClaude() {
        #expect(QuickCommand.parse("open my last email") == nil)
        #expect(QuickCommand.parse("open the file I was working on yesterday") == nil)
        #expect(QuickCommand.parse("go to slack") == nil)
        #expect(QuickCommand.parse("open slack and message sam that I'm running late") == nil)
        #expect(QuickCommand.parse("what's on my calendar") == nil)
        #expect(QuickCommand.parse("") == nil)
        #expect(QuickCommand.parse("pause") == nil)
        #expect(QuickCommand.parse("skip") == nil)
        #expect(QuickCommand.parse("back") == nil)
        #expect(QuickCommand.parse("pause the music")?.args["key"] as? String == "play_pause")
    }
}

@Suite struct PushToTalkTests {
    @Test func holdingKeepsTheTurnOpenThroughPauses() {
        var gate = MicGate(tail: 0.8)
        let quiet = Data(count: 3200) // 0.1 s
        gate.held = true
        #expect(gate.pass(quiet, isSound: false) != .nothing)
        for _ in 0..<30 { #expect(gate.pass(quiet, isSound: false) == .send([quiet])) }
        gate.held = false
        #expect(gate.release() == .endStream)
        #expect(gate.release() == .nothing)
    }
}

@Suite @MainActor struct DiagramEditTests {
    private func flow() throws -> ([BoardItem.Node], [BoardItem.Edge]) {
        let item = try Board.item(tool: "show_diagram", args: ["title": "Funnel", "kind": "flow", "nodes": [["id": "ad", "label": "Ad"], ["id": "form", "label": "Form"], ["id": "call", "label": "Call"]]])
        guard case let .diagram(_, nodes, edges) = item.content else { throw ActionError("no diagram") }
        return (nodes, edges)
    }

    @Test func slotsANewStepInBetween() throws {
        let (nodes, edges) = try flow()
        let (n, e, summary) = try Board.edit(nodes: nodes, edges: edges, ["add_nodes": [["id": "text", "label": "Puff texts", "after": "Form"]]])
        #expect(n.map(\.id) == ["ad", "form", "text", "call"])
        #expect(e.contains { $0.from == "form" && $0.to == "text" } && e.contains { $0.from == "text" && $0.to == "call" })
        #expect(!e.contains { $0.from == "form" && $0.to == "call" })
        #expect(summary.contains("added Puff texts"))
    }

    @Test func removingKeepsTheChainWholeAndRenames() throws {
        let (nodes, edges) = try flow()
        let (n, e, _) = try Board.edit(nodes: nodes, edges: edges, ["remove_nodes": ["form"], "rename_nodes": [["id": "Call", "label": "Audit call"]]])
        #expect(n.map(\.label) == ["Ad", "Audit call"])
        #expect(e == [BoardItem.Edge(from: "ad", to: "call")])
        #expect(throws: ActionError.self) { try Board.edit(nodes: nodes, edges: edges, ["remove_nodes": ["nope"]]) }
        #expect(throws: ActionError.self) { try Board.edit(nodes: nodes, edges: edges, ["remove_nodes": ["ad", "form"]]) }
    }

    @Test func updatesTheDiagramOnTheBoardInPlace() throws {
        let board = Board()
        board.add(try Board.item(tool: "show_diagram", args: ["title": "Funnel", "nodes": [["id": "a", "label": "A"], ["id": "b", "label": "B"]]]))
        board.add(try Board.item(tool: "show_card", args: ["title": "Note", "body": "x"]))
        let id = board.items[1].id
        _ = try board.updateDiagram(["add_edges": [["from": "b", "to": "a", "label": "retry"]]])
        #expect(board.items[0].id == id)
        guard case let .diagram(_, _, edges) = board.items[0].content else { throw ActionError("no diagram") }
        #expect(edges.count == 2)
    }
}

@Suite @MainActor struct StudyDeckTests {
    @Test func missedCardsComeBackSoonKnownOnesLater() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var card = StudyDecks.Card(deck: "Bio", front: "ATP?", back: "Energy", due: now)
        card = StudyDecks.next(card, knew: true, at: now)
        #expect(card.box == 1 && card.due == now.addingTimeInterval(86400))
        card = StudyDecks.next(card, knew: true, at: now)
        #expect(card.box == 2 && card.due == now.addingTimeInterval(3 * 86400))
        card = StudyDecks.next(card, knew: false, at: now)
        #expect(card.box == 0 && card.missed == 1 && card.due == now.addingTimeInterval(600))
        for _ in 0..<10 { card = StudyDecks.next(card, knew: true, at: now) }
        #expect(card.box == StudyDecks.intervals.count - 1)
    }

    @Test func savesDecksSealedAndListsDueCards() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("decks-\(UUID()).sealed")
        defer { try? FileManager.default.removeItem(at: file) }
        let key = SymmetricKey(size: .bits256)
        let decks = StudyDecks(file: file, key: key)
        decks.keep(deck: "Bio", [.init(front: "ATP?", back: "Energy"), .init(front: "DNA?", back: "Code")])
        decks.keep(deck: "Bio", [.init(front: "ATP?", back: "Energy")])
        #expect(decks.cards.count == 2)
        decks.record(deck: "bio", front: "ATP?", knew: true)
        #expect(decks.due().map(\.front) == ["DNA?"])
        let raw = try Data(contentsOf: file)
        #expect(String(data: raw, encoding: .utf8)?.contains("ATP") != true)
        #expect(StudyDecks(file: file, key: key).cards.count == 2)
        #expect(decks.due(deck: "chem").isEmpty)
    }
}

@Suite struct RecapTests {
    @Test func summarizesTheDay() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let spans = [ActivityMemory.Span(app: "Slack", title: "", start: start, end: start.addingTimeInterval(90 * 60)),
                     ActivityMemory.Span(app: "Chrome", title: "", start: start, end: start.addingTimeInterval(30 * 60)),
                     ActivityMemory.Span(app: "Slack", title: "x", start: start, end: start.addingTimeInterval(30 * 60))]
        #expect(Recap.topApps(spans).first?.app == "Slack")
        let (stat, bullets) = Recap.build(.init(spans: spans, todosOpen: ["Call Marcus"], todosDone: ["Send deck"], notes: ["Pricing"], reviewed: 12, missed: 3, due: 4))
        #expect(stat == "2h 30m on the Mac")
        #expect(bullets.first == "Time: Slack 2h, Chrome 30m")
        #expect(bullets.contains("Studied 12 cards, 3 to redo"))
        #expect(Recap.build(.init()).stat == nil && Recap.build(.init()).bullets.isEmpty)
    }

    @Test func firesOnceAfterSixPM() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Chicago")!
        let day = calendar.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 17, minute: 59))!
        let six = calendar.date(byAdding: .minute, value: 1, to: day)!
        #expect(!DailyRecapTimer.isDue(now: day, last: nil, calendar: calendar))
        #expect(DailyRecapTimer.isDue(now: six, last: nil, calendar: calendar))
        #expect(!DailyRecapTimer.isDue(now: six.addingTimeInterval(3600), last: six, calendar: calendar))
        #expect(DailyRecapTimer.isDue(now: six.addingTimeInterval(86400), last: six, calendar: calendar))
    }
}

@Suite @MainActor struct BoardExportTests {
    @Test func writesMarkdown() throws {
        let flow = try Board.item(tool: "show_diagram", args: ["title": "Funnel", "nodes": [["id": "a", "label": "Ad", "detail": "Meta"], ["id": "b", "label": "Call"]]])
        #expect(BoardExport.markdown(flow) == "## Funnel\n\n1. Ad: Meta\n2. Call")
        let card = try Board.item(tool: "show_card", args: ["title": "MRR", "stat": "$18K", "bullets": ["up 12%"]])
        #expect(BoardExport.markdown(card) == "## MRR\n\n**$18K**\n\n- up 12%")
        let cards = try Board.item(tool: "show_flashcards", args: ["title": "Quiz", "cards": [["front": "SAFE?", "back": "Equity later"]]])
        #expect(BoardExport.markdown([card, cards]).contains("- **SAFE?** — Equity later"))
    }
}

@Suite struct StreamingTests {
    @Test func rebuildsAReplyFromEvents() throws {
        var events = StreamEvents()
        var said = ""
        let stream: [[String: Any]] = [
            ["type": "message_start", "message": ["id": "m"]],
            ["type": "content_block_start", "index": 0, "content_block": ["type": "thinking", "thinking": "", "signature": ""]],
            ["type": "content_block_delta", "index": 0, "delta": ["type": "thinking_delta", "thinking": "hmm"]],
            ["type": "content_block_delta", "index": 0, "delta": ["type": "signature_delta", "signature": "sig"]],
            ["type": "content_block_stop", "index": 0],
            ["type": "content_block_start", "index": 1, "content_block": ["type": "text", "text": ""]],
            ["type": "content_block_delta", "index": 1, "delta": ["type": "text_delta", "text": "Let me "]],
            ["type": "content_block_delta", "index": 1, "delta": ["type": "text_delta", "text": "check."]],
            ["type": "content_block_stop", "index": 1],
            ["type": "content_block_start", "index": 2, "content_block": ["type": "tool_use", "id": "t1", "name": "open_app", "input": [String: Any]()]],
            ["type": "content_block_delta", "index": 2, "delta": ["type": "input_json_delta", "partial_json": "{\"name\": \"Sl"]],
            ["type": "content_block_delta", "index": 2, "delta": ["type": "input_json_delta", "partial_json": "ack\"}"]],
            ["type": "content_block_stop", "index": 2],
            ["type": "message_delta", "delta": ["stop_reason": "tool_use"]],
            ["type": "message_stop"],
        ]
        for event in stream { if let text = try events.apply(event) { said += text } }
        #expect(said == "Let me check.\n")
        let reply = events.reply
        #expect(reply["stop_reason"] as? String == "tool_use")
        let blocks = reply["content"] as? [[String: Any]] ?? []
        #expect(blocks[0]["thinking"] as? String == "hmm" && blocks[0]["signature"] as? String == "sig")
        #expect((blocks[2]["input"] as? [String: Any])?["name"] as? String == "Slack")
        #expect(throws: LiveFailure.self) { try events.apply(["type": "error", "error": ["type": "overloaded_error", "message": "busy"]]) }
    }

    @Test func speaksWholeSentencesOnly() {
        let text: Substring = "Your MRR is up twelve percent this month. Most of it came"
        let end = ClaudeClient.sentenceEnd(in: text)
        #expect(end.map { String(text[..<$0]) } == "Your MRR is up twelve percent this month.")
        #expect(ClaudeClient.sentenceEnd(in: "It costs 3.5 dollars and") == nil)
        #expect(ClaudeClient.sentenceEnd(in: "Ok. Sure") == nil)
        #expect(ClaudeClient.sentenceEnd(in: "Got it.\n").map { _ in true } == true)
    }
}

@Suite @MainActor struct LocalServerTests {
    private func request(_ method: String, _ path: String, body: String = "", token: String? = "t0k") -> HTTPRequest {
        var head = "\(method) \(path) HTTP/1.1\r\nhost: 127.0.0.1\r\ncontent-length: \(body.utf8.count)\r\n"
        if let token { head += "Authorization: Bearer \(token)\r\n" }
        return HTTPRequest(Data((head + "\r\n" + body).utf8))!
    }

    @Test func parsesRequestsOnlyOnceComplete() {
        #expect(HTTPRequest(Data("POST /task HTTP/1.1\r\ncontent-length: 10\r\n\r\n{\"a\"".utf8)) == nil)
        let full = request("POST", "/task?x=1", body: "{\"task\":\"hi\"}")
        #expect(HTTPRequest(Data("POST /task HTTP/1.1\r\ncontent-length: -5\r\n\r\nhi".utf8))?.body.isEmpty == true)
        #expect(full.path == "/task" && full.headers["authorization"] == "Bearer t0k" && full.body.count == 13)
    }

    @Test func runsTasksAndAsksQuestions() {
        var ran: [String] = []
        var finish: ((String?) -> Void)?
        let server = LocalServer(token: "t0k") { task, _, done in ran.append(task); finish = done }
        var answers: [(Int, [String: Any])] = []
        server.handle(request("GET", "/healthz", token: nil)) { answers.append(($0, $1)) }
        server.handle(request("GET", "/task/x", token: "nope")) { answers.append(($0, $1)) }
        server.handle(request("POST", "/task", body: #"{"task":"open Slack and find Sam","id":"a1","source":"call"}"#)) { answers.append(($0, $1)) }
        #expect(answers[0].0 == 200 && answers[1].0 == 401)
        #expect(ran == ["open Slack and find Sam"])
        finish?("Which Sam, Park or Lee?")
        #expect(answers.count == 3 && answers[2].1["status"] as? String == "needs_input")
        server.handle(request("POST", "/task", body: #"{"task":"Lee","id":"a1"}"#)) { answers.append(($0, $1)) }
        #expect(ran.last?.contains("Lee") == true && ran.last?.contains("Which Sam") == true)
        #expect(ran.last?.contains("open Slack and find Sam") == true)
        finish?("Found her, she's free at 3.")
        #expect(answers.last?.1["reply"] as? String == "Found her, she's free at 3.")
        server.handle(request("GET", "/task/a1")) { answers.append(($0, $1)) }
        #expect(answers.last?.1["status"] as? String == "done")
        #expect(LocalServer.outcome(nil).status == "failed")
    }

    @Test func neverReplacesAnUnreadableKeyFile() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("env-\(UUID()).env")
        defer { try? FileManager.default.removeItem(at: file) }
        let bytes = Data("KEY=x\n".utf8) + Data([0xFF, 0xFE])
        try bytes.write(to: file)
        #expect(LocalServer.token(file: file) == nil)
        #expect(try Data(contentsOf: file) == bytes)
    }

    @Test func staysOutOfHisOwnSession() {
        var ran: [String] = []
        var busy = true
        let server = LocalServer(token: "t0k", isBusy: { busy }) { task, _, _ in ran.append(task) }
        var answers: [(Int, [String: Any])] = []
        server.handle(request("POST", "/task", body: #"{"task":"one","id":"1"}"#)) { answers.append(($0, $1)) }
        #expect(answers.count == 1 && answers[0].0 == 409, "refused at once, so the relay can use the home chat")
        #expect(ran.isEmpty && server.jobs.isEmpty)
        server.handle(request("GET", "/healthz", token: nil)) { answers.append(($0, $1)) }
        #expect(answers.last?.0 == 200)
        busy = false
        server.handle(request("POST", "/task", body: #"{"task":"one","id":"1"}"#)) { answers.append(($0, $1)) }
        #expect(ran == ["one"])
    }

    @Test func waitingTasksRunOneAtATime() async throws {
        var ran: [String] = []
        var finish: ((String?) -> Void)?
        let server = LocalServer(token: "t0k") { task, _, done in ran.append(task); finish = done }
        server.handle(request("POST", "/task", body: #"{"task":"one","id":"1"}"#)) { _, _ in }
        server.handle(request("POST", "/task", body: #"{"task":"two","id":"2"}"#)) { _, _ in }
        #expect(ran == ["one"])
        finish?("Done.")
        #expect(ran == ["one"], "the next one waits until the agent has let go of the first")
        for _ in 0..<100 where ran.count < 2 { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(ran == ["one", "two"])
    }

    @Test func phoneRelayRequiresExplicitConfiguration() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("jarvis.env")
        #expect(LocalServer.token(file: file) == nil)
        #expect(!FileManager.default.fileExists(atPath: directory.path))

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for text in ["OTHER=value", "JARVIS_APP_TOKEN=", "JARVIS_APP_TOKEN=\"   \""] {
            try text.write(to: file, atomically: true, encoding: .utf8)
            #expect(LocalServer.token(file: file) == nil)
            #expect(try String(contentsOf: file, encoding: .utf8) == text)
        }
        let token = UUID().uuidString
        try "JARVIS_APP_TOKEN=\"\(token)\"".write(to: file, atomically: true, encoding: .utf8)
        #expect(LocalServer.token(file: file) == token)
        #expect(LocalServer.authorized("Bearer \(token)", token: token))
        #expect(!LocalServer.authorized("Bearer x", token: token))
    }
}

@Suite struct ScreenEffects {
    @Test func ideasSettleAroundTheMiddleOnScreen() {
        let spots = (0..<8).map { ScreenFX.spot($0, of: 8) }
        #expect(abs(spots[0].x - 0.5) < 0.001 && spots[0].y < 0.25, "the first idea sits at the top")
        for p in spots {
            #expect((0.1...0.9).contains(p.x) && (0.1...0.9).contains(p.y))
            #expect(hypot(p.x - 0.5, p.y - 0.5) > 0.2, "clear of the center topic")
        }
        #expect(Set(spots.map { "\(Int($0.x * 100)),\(Int($0.y * 100))" }).count == 8)
    }

    /// Two-line cards at their widest, on a small laptop screen.
    @Test func ideasNeverOverlap() {
        let screen = CGSize(width: 1440, height: 900), card = CGSize(width: 248, height: 56)
        for count in 1...ScreenFX.maxIdeas {
            let rects = (0..<count).map { i -> CGRect in
                let spot = ScreenFX.spot(i, of: count)
                return CGRect(x: spot.x * screen.width - card.width / 2, y: spot.y * screen.height - card.height / 2, width: card.width, height: card.height)
            }
            let topic = CGRect(x: 720 - 170, y: 450 - 26, width: 340, height: 52)
            for (i, rect) in rects.enumerated() {
                #expect(!rect.intersects(topic), "\(i) of \(count) covers the topic")
                #expect(!rects[(i + 1)...].contains { $0.intersects(rect) }, "\(i) of \(count) overlaps another")
            }
        }
    }

    @MainActor @Test func brainstormToolsTouchNothing() {
        for name in ["brainstorm_ideas", "clear_ideas"] {
            #expect(Toolbox.handsOff.contains(name) && Toolbox.changesNothing.contains(name))
        }
    }
}

@Suite struct BoardMove {
    @Test func movingTheBoardIsInstant() {
        let call = QuickCommand.parse("make the board smaller")
        #expect(call?.name == "move_board" && call?.args["size"] as? String == "smaller")
        let away = QuickCommand.parse("move the board out of the way")
        #expect(away?.args["side"] as? String == "bottom right")
    }

    @Test func theBoardNeverComesBackTinyOrOffScreen() {
        let area = CGRect(x: 0, y: 0, width: 1470, height: 923)
        #expect(BoardWindow.fitted(CGRect(x: 549, y: 671, width: 1, height: 1), in: area).size == BoardWindow.minSize)
        #expect(area.contains(BoardWindow.fitted(CGRect(x: 3000, y: -900, width: 560, height: 620), in: area)))
        let fine = CGRect(x: 24, y: 279, width: 560, height: 620)
        #expect(BoardWindow.fitted(fine, in: area) == fine)
    }
}

@Suite struct HotkeyTap {
    @Test func aQuickTapTogglesAndAHoldTalks() {
        let now = Date()
        #expect(Agent.isTap(pressedAt: now, releasedAt: now.addingTimeInterval(0.15)))
        #expect(!Agent.isTap(pressedAt: now, releasedAt: now.addingTimeInterval(1.2)))
    }
}

@Suite struct UpgradeBatchOneTests {
    private func date(hour: Int) -> Date {
        var c = DateComponents(); c.year = 2026; c.month = 12; c.day = 16; c.hour = hour
        return Calendar.current.date(from: c)!
    }

    @Test func quietHoursWrapMidnight() {
        #expect(Personality.isQuietHours(date(hour: 23)))
        #expect(Personality.isQuietHours(date(hour: 3)))
        #expect(!Personality.isQuietHours(date(hour: 7)))
        #expect(!Personality.isQuietHours(date(hour: 21)))
    }

    @Test func toneLines() {
        #expect(Personality.promptLines(.normal, at: date(hour: 12), whisper: true, walk: false, glossary: nil) == nil)
        #expect(Personality.promptLines(.terse, at: date(hour: 12), whisper: true, walk: false, glossary: nil)?.contains("terse") == true)
        #expect(Personality.promptLines(.normal, at: date(hour: 23), whisper: true, walk: false, glossary: nil)?.contains("LATE NIGHT") == true)
        #expect(Personality.promptLines(.normal, at: date(hour: 23), whisper: false, walk: false, glossary: nil) == nil)
        #expect(Personality.speakingVolume(0.5, at: date(hour: 23), whisper: true) < 0.5)
        #expect(Personality.speakingVolume(0.5, at: date(hour: 12), whisper: true) == 0.5)
    }

    @Test @MainActor func chimesStayQuieterThanTheVoice() {
        for kind in Chimes.Kind.allCases {
            #expect(Chimes.volume(for: kind, at: date(hour: 12), voice: 0.45) < 0.45)
        }
        #expect(Chimes.volume(for: .done, at: date(hour: 23), voice: 0.45) < Chimes.volume(for: .done, at: date(hour: 12), voice: 0.45))
    }

    @Test func ribbonNeverFinishesEarly() {
        #expect(Immersion.progress(afterSteps: 0) == 0)
        #expect(Immersion.progress(afterSteps: 1) > 0.15)
        #expect(Immersion.progress(afterSteps: 50) <= 0.92)
        #expect(Immersion.progress(afterSteps: 3) > Immersion.progress(afterSteps: 2))
    }

    @Test @MainActor func savingsCountAndKeepTwoMonths() {
        let defaults = UserDefaults(suiteName: "savings-test-\(UUID().uuidString)")!
        let savings = Savings(defaults: defaults)
        #expect(Savings.estimate(tools: ["ask_jarvis"]) > Savings.estimate(tools: ["click"]))
        savings.record(tools: ["click", "type"], at: date(hour: 12))
        savings.record(tools: ["ask_jarvis"], at: date(hour: 13))
        #expect(savings.week(until: date(hour: 14)) == Savings.estimate(tools: ["click", "type"]) + Savings.estimate(tools: ["ask_jarvis"]))
        savings.record(tools: [], at: date(hour: 12).addingTimeInterval(90 * 86400))
        #expect(savings.days.count == 1)
        #expect(Savings(defaults: defaults).days.count == 1)
        #expect(Savings.format(30) == "1 min")
        #expect(Savings.format(5400) == "1 h 30 min")
        #expect(Savings.format(3600) == "1 h")
    }

    @Test func slashCommands() {
        #expect(SlashCommand.expand("/note call Marcus") == "Take a note: call Marcus")
        #expect(SlashCommand.expand("/BRIEF") == "Good morning. Give me my brief.")
        #expect(SlashCommand.expand("/nope x") == "/nope x")
        #expect(SlashCommand.expand("plain words") == "plain words")
        #expect(SlashCommand.matches("/b").map(\.name) == ["brief", "board"])
        #expect(SlashCommand.matches("/note x").isEmpty)
    }

    @Test @MainActor func killSwitchAndChecksAreInstant() {
        #expect(QuickCommand.parse("Jarvis, stop everything")?.name == "pause_all")
        #expect(QuickCommand.parse("resume everything")?.name == "resume_all")
        #expect(QuickCommand.parse("run a self check")?.name == "self_check")
        for name in ExtraTools.names {
            #expect(Toolbox.handsOff.contains(name))
            #expect(Toolbox.functions.contains { $0["name"] as? String == name })
        }
    }

    @Test func checkSummary() {
        let ok = SelfCheck.Item(name: "Key", ok: true, fix: nil)
        let bad = SelfCheck.Item(name: "Mic", ok: false, fix: "Settings")
        #expect(SelfCheck.summary([ok]) == "All 1 checks passed.")
        #expect(SelfCheck.summary([ok, bad]).contains("Mic (Settings)"))
    }
}

@Suite struct UpgradeBatchTwoTests {
    @Test func spokenTimers() {
        #expect(Rhythm.spoken("set a timer for 10 minutes")?.minutes == 10)
        #expect(Rhythm.spoken("set a timer for 10 minutes for tea")?.label == "Tea")
        #expect(Rhythm.spoken("remind me in 20 minutes to call bob")?.label == "Call bob")
        #expect(Rhythm.spoken("timer 90 seconds")?.minutes == 1.5)
        #expect(Rhythm.spoken("set a timer for two hours")?.minutes == 120)
        #expect(Rhythm.spoken("remind me to call bob") == nil)
        #expect(Rhythm.spoken("open slack") == nil)
        #expect(QuickCommand.parse("set a timer for 5 minutes")?.name == "set_timer")
    }

    @Test func clockTimesAreWorkedOutByTheApp() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Chicago"))
        func at(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date { calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))! }
        let now = at(12, 16, 19, 39)
        func ends(_ time: String, _ date: String? = nil) throws -> Date { try Rhythm.clockTime(time, date: date, now: now, calendar: calendar) }
        #expect(try ends("17:00") == at(12, 17, 17, 0))
        #expect(try ends("5 p.m.") == at(12, 17, 17, 0))
        #expect(try ends("21:15") == at(12, 16, 21, 15))
        #expect(try ends("12:00 AM") == at(12, 17, 0, 0))
        // More than a day away, past the limit on minutes.
        #expect(try ends("12:00", "2026-12-18") == at(12, 18, 12, 0))
        // The clocks go forward on March 14, 2027: still 5 PM.
        let spring = try Rhythm.clockTime("17:00", now: calendar.date(from: DateComponents(year: 2027, month: 3, day: 13, hour: 19))!, calendar: calendar)
        #expect(calendar.dateComponents([.day, .hour, .minute], from: spring) == DateComponents(day: 14, hour: 17, minute: 0))
        for (time, date) in [("5", nil), ("25:00", nil), ("17:75", nil), ("13:00 pm", nil), ("soon", nil), ("17:00", "2026-12-15"), ("17:00", "2026-02-30"), ("17:00", "Friday")] as [(String, String?)] {
            #expect(throws: ActionError.self) { try ends(time, date) }
        }
        func said(_ date: Date) -> String { Rhythm.confirmation(Rhythm.Countdown(label: "Call Klaus", ends: date), now: now, calendar: calendar) }
        #expect(said(at(12, 17, 17, 0)).contains("goes off at 5:00 PM tomorrow, 21h 21m from now"))
        #expect(said(at(12, 16, 19, 49)).contains("7:49 PM today, 10m from now"))
        #expect(said(at(12, 18, 12, 0)).contains("12:00 PM on Friday, December 18"))
    }

    @Test @MainActor func timersFireAndStreaksCount() {
        let rhythm = Rhythm(defaults: UserDefaults(suiteName: "rhythm-\(UUID().uuidString)")!)
        let now = Date()
        rhythm.add(minutes: 1, label: "Tea", now: now)
        rhythm.add(minutes: 30, label: "Focus", focus: true, now: now)
        #expect(rhythm.timers.first?.label == "Tea")
        #expect(rhythm.cancel("tea") == 1)
        #expect(rhythm.timers.count == 1)
        #expect(Rhythm.remaining(rhythm.timers[0], now: now) == "30m")
        rhythm.markFocus(on: now.addingTimeInterval(-86400))
        rhythm.markFocus(on: now.addingTimeInterval(-2 * 86400))
        #expect(rhythm.streak(until: now) == 2)
        rhythm.markFocus(on: now)
        #expect(rhythm.streak(until: now) == 3)
        #expect(Rhythm.streak([], until: now) == 0)
    }

    @Test func servicesRequests() {
        #expect(ServicesProvider.request(for: "  hi  ", rewrite: true).hasSuffix("hi"))
        #expect(ServicesProvider.request(for: "x", rewrite: false).contains("selected"))
    }
}

@Suite struct UpgradeBatchThreeTests {
    @Test @MainActor func questsAreForToday() {
        let daily = Daily(defaults: UserDefaults(suiteName: "daily-\(UUID().uuidString)")!)
        let now = Date()
        daily.setQuests(["Call Marcus", "Send proposal", "Record ad", "Fourth"], now: now)
        #expect(daily.current(now: now).count == 3)
        let first = daily.complete("marcus", now: now)
        #expect(first.found && !first.allDone)
        #expect(daily.complete("marcus", now: now).found == false)
        #expect(daily.current(now: now.addingTimeInterval(86400 * 2)).isEmpty)
        #expect(daily.describe(now: now).contains("[x] Call Marcus"))
    }

    @Test func onceDaily() {
        let cal = Calendar.current
        let evening = cal.date(bySettingHour: 19, minute: 5, second: 0, of: Date())!
        let morning = cal.date(bySettingHour: 9, minute: 0, second: 0, of: Date())!
        #expect(Daily.isOnceDaily(now: evening, hour: 19, last: nil))
        #expect(!Daily.isOnceDaily(now: morning, hour: 19, last: nil))
        #expect(!Daily.isOnceDaily(now: evening, hour: 19, last: evening))
    }

    @Test func welcomeLines() {
        let morning = Calendar.current.date(bySettingHour: 8, minute: 0, second: 0, of: Date())!
        let lines = Daily.welcomeLines(now: morning, todos: ["Call Bob"], timers: 0, streak: 3, due: 2, quests: [])
        #expect(lines.first == "Good morning, \(Settings.firstName).")
        #expect(lines.contains { $0.contains("Call Bob") })
        #expect(lines.contains { $0.contains("3-day") })
    }
}

@Suite struct UpgradeBatchFourTests {
    @Test @MainActor func favoritesPinOnceAndCap() {
        let daily = Daily(defaults: UserDefaults(suiteName: "fav-\(UUID().uuidString)")!)
        for i in 0..<8 { daily.pin("request \(i)") }
        daily.pin("REQUEST 7")
        #expect(daily.favorites.count == 6)
        #expect(daily.favorites.first == "REQUEST 7")
        #expect(daily.unpin("request 6") == 1)
    }

    @Test func quoteIsStablePerDay() {
        let lines = ["- Price on value, never on hours spent", "short", "Marcus's case study opens every pitch deck"]
        let a = Daily.quote(from: lines, day: "2026-12-16")
        #expect(a == Daily.quote(from: lines, day: "2026-12-16"))
        #expect(a != nil && a != "short")
        #expect(Daily.quote(from: ["tiny"], day: "2026-12-16") == nil)
    }

    @Test func suitUpIsInstant() {
        #expect(QuickCommand.parse("Jarvis suit up")?.name == "suit_up")
    }
}

@Suite struct UpgradeBatchFiveTests {
    @Test func exportFiles() {
        let b = ExportAll.build(notes: [("Pricing", "value based")], todos: [("Call Bob", false), ("Ship", true)],
                                cards: [("Sales", "Say \"hi\"", "hello, there")], favorites: ["brief"])
        #expect(b.notes.contains("## Pricing"))
        #expect(b.todos.contains("- [ ] Call Bob") && b.todos.contains("- [x] Ship"))
        #expect(b.cards.contains("\"Say \"\"hi\"\"\",\"hello, there\""))
    }

    @Test func tourIsInstant() {
        #expect(QuickCommand.parse("what can you do") == nil)
        #expect(QuickCommand.parse("give me a tour")?.name == "tour")
        #expect(Tour.tryThese.count >= 5)
    }
}

@Suite struct ScreenDeadlineTests {
    @Test @MainActor func slowWorkTimesOut() async {
        await #expect(throws: ActionError.self) {
            try await Screen.deadline(0.1) { try await Task.sleep(nanoseconds: 2_000_000_000); return 1 }
        }
        let fast = try? await Screen.deadline(1) { 7 }
        #expect(fast == 7)
    }
}

@Suite struct UpgradeBatchSixTests {
    @Test func walkModeAndGlossaryReachThePrompt() {
        let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!
        let lines = Personality.promptLines(.normal, at: noon, whisper: true, walk: true, glossary: "OS: Acme OS") ?? ""
        #expect(lines.contains("WALK MODE"))
        #expect(lines.contains("OS: Acme OS"))
        #expect(Personality.promptLines(.normal, at: noon, whisper: true, walk: false, glossary: nil) == nil)
    }

    @Test func glossaryReplacesATerm() {
        let once = Glossary.updated("", term: "OS", meaning: "Acme OS")
        let twice = Glossary.updated(once + "Marcus: pool builder\n", term: "os", meaning: "Acme operating system")
        #expect(twice.contains("Marcus: pool builder"))
        #expect(twice.contains("os: Acme operating system"))
        #expect(!twice.contains("OS: Acme OS\n"))
    }

    @Test func decisionLines() {
        let line = Glossary.decisionLine("Meta at $15/day", why: "test cheaply", on: Date(timeIntervalSince1970: 86_400))
        #expect(line.hasPrefix("- 1970-01-0"))
        #expect(line.hasSuffix("(why: test cheaply)"))
        #expect(QuickCommand.parse("walk mode")?.name == "walk_mode")
    }
}

@Suite struct UpgradeBatchSevenTests {
    @Test @MainActor func forgetLastLine() throws {
        let notes = JarvisNotes(file: nil)
        try notes.write(title: "Ideas", text: "one")
        try notes.write(title: "Ideas", text: "two")
        #expect(try notes.forgetLast() == "two")
        #expect(notes.notes.first?.text == "one")
        #expect(try notes.forgetLast() == "one")
        #expect(notes.notes.isEmpty)
        #expect(try notes.forgetLast() == nil)
    }

    @Test func forgetAndStatsAreInstant() {
        #expect(QuickCommand.parse("scratch that")?.name == "forget_last_note")
        #expect(QuickCommand.parse("my stats")?.name == "my_stats")
    }
}

@Suite struct UpgradeBatchEightTests {
    @Test @MainActor func boardUndo() {
        let board = Board()
        #expect(!board.undo())
        board.add(BoardItem(title: "A", content: .card(kind: "info", body: nil, bullets: [], stat: nil)))
        board.add(BoardItem(title: "B", content: .card(kind: "info", body: nil, bullets: [], stat: nil)))
        board.clear()
        #expect(board.items.isEmpty)
        #expect(board.undo())
        #expect(board.items.map(\.title) == ["B", "A"])
        #expect(board.undo())
        #expect(board.items.map(\.title) == ["A"])
    }

    @Test @MainActor func namedBoards() throws {
        let board = Board()
        #expect(throws: ActionError.self) { try board.save(as: "empty") }
        board.add(BoardItem(title: "Pricing", content: .card(kind: "info", body: nil, bullets: [], stat: nil)))
        _ = try board.save(as: "Pricing Session")
        board.clear()
        _ = try board.restore("pricing")
        #expect(board.items.map(\.title) == ["Pricing"])
        #expect(throws: ActionError.self) { try board.restore("funnel") }
        #expect(board.undo())
        #expect(board.items.isEmpty)
    }

    @Test @MainActor func ratingsAreLogged() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("rating-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let key = SymmetricKey(size: .bits256)
        let log = ImprovementLog(folder: folder, key: key)
        log.reply("The funnel has three steps.")
        log.reply("")
        #expect(log.lastReply == "The funnel has three steps.")
        log.rated(false, note: "wrong order")
        let lines = ImprovementLog.export(days: 1, folder: folder, key: key)
        #expect(lines.contains { $0.contains("\"rating\"") && $0.contains("wrong order") && $0.contains("three steps") })
        #expect(QuickCommand.parse("thumbs down")?.name == "rate_reply")
    }

}

@Suite struct MeetingTests {
    private func line(_ speaker: String, _ text: String, _ at: TimeInterval) -> MeetingRecord.Line { .init(speaker: speaker, text: text, at: at) }

    @Test func coachesOnTheirQuestionsAndAfterEnoughTalk() {
        let question = line("Them", "So how much does it cost?", 30)
        #expect(MeetingCoach.shouldCoach(newWords: 6, sinceLast: 10, lastLine: question, busy: false))
        #expect(!MeetingCoach.shouldCoach(newWords: 6, sinceLast: 10, lastLine: question, busy: true))
        #expect(!MeetingCoach.shouldCoach(newWords: 6, sinceLast: 3, lastLine: question, busy: false))
        #expect(!MeetingCoach.shouldCoach(newWords: 6, sinceLast: 10, lastLine: line("Me", "Any questions?", 30), busy: false))
        #expect(MeetingCoach.shouldCoach(newWords: 60, sinceLast: 10, lastLine: nil, busy: false))
        #expect(MeetingCoach.shouldCoach(newWords: 25, sinceLast: 50, lastLine: nil, busy: false))
        #expect(!MeetingCoach.shouldCoach(newWords: 25, sinceLast: 20, lastLine: nil, busy: false))
    }

    @Test func readsCardsAndDropsRepeats() {
        let reply = #"Sure {"cards": [{"kind": "ask", "text": "Who else signs off?"}, {"kind": "weird", "text": "Mention the pool builder"}, {"kind": "fact", "text": "old card"}, {"kind": "say", "text": ""}]}"#
        let cards = MeetingCoach.parseCards(reply, avoiding: ["Old card"])
        #expect(cards.map(\.text) == ["Who else signs off?", "Mention the pool builder"])
        #expect(cards.map(\.kind) == [.ask, .say])
        #expect(MeetingCoach.parseCards("no json").isEmpty)
    }

    @Test func readsTheSummaryAndKnowsWhichItemsAreHis() throws {
        let reply = #"{"title": "Dana, Blue Pools intro", "summary": "Dana wants faster quotes.", "decisions": ["Trial in January"], "action_items": [{"task": "Send the proposal", "owner": "me", "due": "Friday"}, {"task": "Share call volumes", "owner": "Dana", "due": ""}, {"task": ""}], "follow_ups": ["Email recap"], "open_questions": []}"#
        let summary = try #require(MeetingRecord.parseSummary(reply))
        #expect(summary.title == "Dana, Blue Pools intro")
        #expect(summary.actionItems.count == 2)
        #expect(summary.actionItems[0].isMine && summary.actionItems[0].due == "Friday")
        #expect(!summary.actionItems[1].isMine && summary.actionItems[1].due == nil)
        #expect(MeetingRecord.parseSummary(#"{"title": "x"}"#) == nil)
    }

    @Test func writesAFileTheBackOfficeCanRead() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var record = MeetingRecord(title: "Intro: Dana", goal: "Book a trial", started: start)
        record.lines = [line("Them", "We miss calls on weekends.", 65), line("Me", "How many a week?", 3725)]
        #expect(record.markdown().contains("in progress"))
        record.ended = start.addingTimeInterval(3800)
        record.summary = .init(title: "Dana, Blue Pools intro", summary: "Dana wants faster quotes.",
                               actionItems: [.init(task: "Send the proposal", owner: "", due: "Friday")])
        let text = record.markdown()
        #expect(text.hasPrefix("---\ntitle: Dana, Blue Pools intro\n"))
        #expect(text.contains("minutes: 63"))
        #expect(text.contains("Goal: Book a trial"))
        #expect(text.contains("- [ ] Send the proposal (\(Settings.userName), Friday)"))
        #expect(text.contains("[00:01:05] Them: We miss calls on weekends.\n[01:02:05] Me: How many a week?"))
        #expect(record.fileName.hasSuffix("-dana-blue-pools-intro.md"))
        #expect(record.transcript(last: 60) == "[01:02:05] Me: How many a week?")
        #expect(MeetingRecord.slug("!!!") == "meeting")
        #expect(MeetingRecord.oneLine("a: b\nc") == "a - b c")
    }

    @Test func findsTheLastMeetingWithTheSamePerson() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try "# Dana intro\n## Summary\nOld\n## Transcript\nsecret words".write(to: folder.appendingPathComponent("2026-12-01-0900-dana.md"), atomically: true, encoding: .utf8)
        try "# Dana follow up\n## Summary\nNewer\n## Transcript\nx".write(to: folder.appendingPathComponent("2026-12-08-0900-dana.md"), atomically: true, encoding: .utf8)
        let found = try #require(MeetingCoach.earlierMeeting(about: "Call with Dana", in: folder))
        #expect(found.contains("Newer") && !found.contains("Transcript"))
        #expect(MeetingCoach.earlierMeeting(about: "Weekly sync", in: folder) == nil)
    }
}

@Suite struct SidePillTests {
    private func event(_ id: String, inMinutes: Double, length: Double = 30, now: Date) -> UpcomingEvent {
        UpcomingEvent(id: id, title: id, start: now.addingTimeInterval(inMinutes * 60), end: now.addingTimeInterval((inMinutes + length) * 60),
                      joinURL: nil, docs: [], attendees: [], notes: "")
    }

    @Test func findsJoinLinksAndDocsInGoogleNotes() {
        let notes = "<p>Agenda: <a href=\"https://docs.google.com/document/d/abc\">doc</a></p>Join: https://meet.google.com/abc-defg-hij &amp; https://example.com/x https://www.notion.so/team/Plan-123"
        let links = CalendarLinks.split(url: nil, location: "Room 4", notes: notes)
        #expect(links.join?.absoluteString == "https://meet.google.com/abc-defg-hij")
        #expect(links.docs.map(\.host) == ["docs.google.com", "www.notion.so"])
        #expect(CalendarLinks.isJoin(URL(string: "https://us02web.zoom.us/j/123")!))
        #expect(!CalendarLinks.isJoin(URL(string: "https://zoom.us.evil.com/j/1")!))
    }

    @Test func suggestsTheMeetingFiveMinutesOut() {
        let now = Date()
        let soon = event("soon", inMinutes: 4.2, now: now)
        let later = event("later", inMinutes: 40, now: now)
        #expect(PillSuggestion.pick(events: [later, soon], now: now, frontApp: nil, inMeeting: false, dismissed: []) == .meetingSoon(soon, minutes: 5))
        #expect(PillSuggestion.pick(events: [later], now: now, frontApp: nil, inMeeting: false, dismissed: []) == nil)
        #expect(PillSuggestion.pick(events: [soon], now: now, frontApp: nil, inMeeting: false, dismissed: ["soon:soon"]) == nil)
    }

    @Test func offersMeetingModeOnlyWhenItIsOff() {
        let now = Date()
        let running = event("running", inMinutes: -3, now: now)
        #expect(PillSuggestion.pick(events: [running], now: now, frontApp: nil, inMeeting: false, dismissed: []) == .meetingNow(running))
        #expect(PillSuggestion.pick(events: [running], now: now, frontApp: "zoom.us", inMeeting: true, dismissed: []) == nil)
        #expect(PillSuggestion.pick(events: [], now: now, frontApp: "zoom.us", inMeeting: false, dismissed: []) == .callApp("zoom.us"))
        #expect(PillSuggestion.pick(events: [], now: now, frontApp: "Safari", inMeeting: false, dismissed: []) == nil)
    }

    /// The window takes its height from the view. It once came out zero, which hid the pill.
    /// An Agent starts the activity memory, so this stays away from the real Jarvis folder.
    @MainActor @Test(.enabled(if: ["CFFIXED_USER_HOME", "CI"].contains { ProcessInfo.processInfo.environment[$0] != nil }))
    func reportsItsHeightToTheWindow() {
        _ = NSApplication.shared
        let model = PillModel()
        model.contentHeight = 0
        let none = SidePill.Actions(openBoard: {}, openTasks: {}, openPanel: {})
        let host = NSHostingView(rootView: SidePillView(model: model, agent: Agent(), calendar: .shared, actions: none))
        host.sizingOptions = []
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: SidePill.railWidth, height: 160), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        let rail = model.contentHeight
        #expect(rail > 100 && rail < 220)
        snapshot(host, "rail")

        model.selected = event("Demo call", inMinutes: 4, now: Date())
        model.expanded = true
        window.setContentSize(CGSize(width: SidePill.railWidth + SidePill.gap + SidePill.cardWidth, height: 400))
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        #expect(model.contentHeight > rail)
        window.setContentSize(CGSize(width: window.frame.width, height: model.contentHeight))
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        snapshot(host, "card")
    }

    /// Saves pictures to look at when JARVIS_SNAPSHOTS names a folder.
    @MainActor private func snapshot(_ view: NSView, _ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["JARVIS_SNAPSHOTS"],
              let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: image)
        try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("pill-\(name).png"))
    }
}

@Suite struct PillPlacementTests {
    let area = CGRect(x: 0, y: 0, width: 1440, height: 900)

    @Test func openingTheCardKeepsTheRailWhereItWas() {
        let closed = SidePill.frame(area: area, expanded: false, contentHeight: 180, railHeight: 180, position: 0.6)
        let open = SidePill.frame(area: area, expanded: true, contentHeight: 420, railHeight: 180, position: 0.6)
        #expect(open.maxY == closed.maxY)
        #expect(open.maxX == area.maxX && closed.maxX == area.maxX)
        #expect(open.height == 420)
    }

    @Test func staysOnScreenAtBothEnds() {
        let low = SidePill.frame(area: area, expanded: true, contentHeight: 420, railHeight: 180, position: 0.05)
        #expect(low.minY >= area.minY + 10)
        let high = SidePill.frame(area: area, expanded: false, contentHeight: 180, railHeight: 180, position: 0.95)
        #expect(high.maxY <= area.maxY - 10)
    }
}

@Suite struct KnowledgeTests {
    @Test func dropsFillerWords() {
        #expect(Knowledge.terms("what did Marcus say about the pool quote?") == ["marcus", "say", "pool", "quote"])
    }

    @Test func paragraphsWithEveryWordComeFirst() {
        let text = "Marcus runs a pool company.\n\nPool quotes take 5 minutes now.\n\nMarcus approved the pool case study numbers."
        let found = Knowledge.passages(text, words: ["marcus", "pool"]).sorted { $0.score > $1.score }
        #expect(found.count == 3)
        #expect(found[0].score > 10)
    }

    @Test func aMatchDeepInALongListIsStillShown() {
        let list = (1...40).map { "- Fact \($0) about something else entirely, long enough to fill space." }.joined(separator: "\n")
        let found = Knowledge.passages(list + "\n- Marcus approved the proof.\n- Last fact.", words: ["marcus"])
        #expect(found.count == 1 && found[0].text.contains("Marcus approved the proof."))
        #expect(found[0].text.count <= 900)
    }

    @Test func findsNamesThatSoundTheSame() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try "# Leads\n\nA plumbing lead is Klaus Weber. Class starts at nine. We met Marcus and Klaus on Friday, close to noon.".write(to: folder.appendingPathComponent("leads.md"), atomically: true, encoding: .utf8)
        let files = try Knowledge.readDocuments(in: [("memory", folder)]).documents
        #expect(try Knowledge.soundAlikes(["clause", "plumbing"], in: files) == ["clause": "Klaus"])
        #expect(try Knowledge.soundAlikes(["claus"], in: files) == ["claus": "Klaus"])
        // Right already, or nothing like it.
        #expect(try Knowledge.soundAlikes(["klaus", "marcus", "close", "class", "friday"], in: files).isEmpty)
    }

    @Test func searchesMarkdownFolders() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try "# Clients\n\nDana runs Blue Pools in Austin.".write(to: folder.appendingPathComponent("clients.md"), atomically: true, encoding: .utf8)
        try "unrelated".write(to: folder.appendingPathComponent("other.md"), atomically: true, encoding: .utf8)
        let files = try Knowledge.readDocuments(in: [("memory", folder)]).documents
        let hits = try Knowledge.search(["dana", "pools"], in: files, limit: 8)
        #expect(hits.map(\.source) == ["memory: clients"])
    }
}

@Suite struct CachingTests {
    @MainActor @Test func rulesAndToolsAreOneCachedPrefix() {
        let system = ClaudeClient.system
        #expect((system.last?["cache_control"] as? [String: Any])?["ttl"] as? String == "1h")
        #expect(system.dropLast().allSatisfy { $0["cache_control"] == nil })
        let warm = ClaudeClient.warmUpBody()
        #expect(warm["max_tokens"] as? Int == 0)
        #expect(warm["cache_control"] == nil)
    }

    @Test func sonnetSkipsThinkingWhileDoing() {
        let work = ClaudeClient.speed(model: "claude-sonnet-5-5", mode: .work)
        #expect(work.thinking["type"] as? String == "between_tools" && work.effort == "low")
        #expect(ClaudeClient.speed(model: "claude-sonnet-5-5", mode: .study).thinking["type"] as? String == "adaptive")
        #expect(ClaudeClient.speed(model: "claude-opus-5-5", mode: .work).thinking["type"] as? String == "adaptive")
    }

    @MainActor @Test func doneEndsATaskWithoutTouchingAnything() {
        #expect(ClaudeClient.tools.contains { $0["name"] as? String == Toolbox.done })
        #expect(Toolbox.handsOff.contains(Toolbox.done) && Toolbox.changesNothing.contains(Toolbox.done))
    }

    @Test func streamKeepsTheUsage() throws {
        var events = StreamEvents()
        _ = try events.apply(["type": "message_start", "message": ["id": "m", "usage": ["input_tokens": 40, "cache_read_input_tokens": 15600]]])
        _ = try events.apply(["type": "message_delta", "delta": ["stop_reason": "end_turn"], "usage": ["output_tokens": 12]])
        let usage = events.reply["usage"] as? [String: Any]
        #expect(usage?["cache_read_input_tokens"] as? Int == 15600)
        #expect(usage?["output_tokens"] as? Int == 12)
    }
}

@Suite struct DictationFormatTests {
    @Test func tidiesWithoutAModel() {
        #expect(DictationFormat.tidy("um so I think uh we should ship it") == "So I think we should ship it.")
        #expect(DictationFormat.tidy("send it to to Dana") == "Send it to Dana.")
        #expect(DictationFormat.tidy("is it done?") == "Is it done?")
        #expect(DictationFormat.tidy("   ") == "")
    }

    @Test func rejectsRepliesThatAnswerInsteadOfCleaning() {
        let raw = "um can you tell Dana the call moved to four"
        #expect(DictationFormat.accept("Can you tell Dana the call moved to 4?", raw: raw) == "Can you tell Dana the call moved to 4?")
        #expect(DictationFormat.accept("\"Tell Dana the call moved to 4.\"", raw: raw) == "Tell Dana the call moved to 4.")
        #expect(DictationFormat.accept(String(repeating: "Sure, here is a long answer about scheduling. ", count: 6), raw: raw) == nil)
        #expect(DictationFormat.accept("Ok", raw: raw) == nil)
        #expect(DictationFormat.accept(nil, raw: raw) == nil)
    }
}

@Suite struct DashboardTests {
    @Test func readsEachSectionOnItsOwn() {
        let json: [String: Any] = [
            "email": ["sentToday": 12, "sentWeek": 300, "repliesWeek": 3, "bouncesWeek": 1, "activeLeads": 40,
                      "replies": [["from_email": "dana@example.com", "subject": "Re: audit", "snippet": "sure", "intent": "interested", "received_at": "2026-12-16T10:00:00Z"]],
                      "sentByDay": ["2026-12-16": 12]],
            "approvals": ["waiting": 2, "items": [["id": "1", "kind": "email", "summary": "Reply to Dana"]]],
            "investors": ["error": "CRM token missing"],
        ]
        let data = DashboardData.parse(json)
        #expect(data.email?.sentWeek == 300)
        #expect(data.email?.replies.first?.intent == "interested")
        #expect(data.approvalsWaiting == 2 && data.approvals.first?.summary == "Reply to Dana")
        #expect(data.investors == nil && data.investorsError == "CRM token missing")
        #expect(DashboardData.parse(["email": ["error": "down"]]).emailError == "down")
    }

    @Test func barsAndRate() {
        let now = ISO8601DateFormatter().date(from: "2026-12-16T18:00:00Z")!
        let bars = DashboardData.bars(["2026-12-16": 5, "2026-12-03": 2], now: now, timeZone: TimeZone(identifier: "America/Chicago")!)
        #expect(bars.count == 14 && bars.last?.sent == 5 && bars.first?.day == "2026-12-03" && bars.first?.sent == 2)
        #expect(DashboardData.rate(sent: 0, replies: 0) == "0%")
        #expect(DashboardData.rate(sent: 300, replies: 3) == "1%")
        #expect(DashboardData.rate(sent: 1000, replies: 3) == "0.3%")
    }

    @Test func readsT3ThreadList() {
        let rows = ThreadRow.parse("noise\n[{\"threadId\":\"t1\",\"title\":\"Morning plan\",\"status\":\"idle\",\"waitingForInput\":true},{\"threadId\":\"t2\",\"title\":\"\"}]")
        #expect(rows.map(\.id) == ["t1", "t2"] && rows[0].needsInput && rows[1].title == "Untitled")
    }
}

@Suite struct PillPeekTests {
    @Test func peekWidensOnlyWhileClosed() {
        let area = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let rail = SidePill.frame(area: area, expanded: false, contentHeight: 200, railHeight: 200, position: 0.6)
        let peek = SidePill.frame(area: area, expanded: false, contentHeight: 200, railHeight: 200, position: 0.6, peeking: true)
        let open = SidePill.frame(area: area, expanded: true, contentHeight: 420, railHeight: 200, position: 0.6, peeking: true)
        #expect(rail.width == SidePill.railWidth)
        #expect(peek.width == SidePill.railWidth + SidePill.gap + SidePill.peekWidth && peek.maxX == area.maxX)
        #expect(open.width == SidePill.railWidth + SidePill.gap + SidePill.cardWidth)
        #expect(peek.maxY == rail.maxY)
    }

    @Test func dashboardPromptsNeverSend() {
        let reply = DashboardData.Reply(from: "klaus@example.com", subject: "Re: audit", snippet: "Sounds good, when?", intent: "interested", received: "")
        #expect(DashboardPrompts.reply(reply).contains("Don't send"))
        #expect(DashboardPrompts.approval(.init(id: "9", kind: "email", summary: "Follow up Dana")).contains("Don't approve or send"))
    }
}

@Suite struct MeetingFileTests {
    @Test func titleFromHeadingDateFromName() {
        let url = URL(fileURLWithPath: "/tmp/2026-12-16-1430-dana-intro.md")
        let file = MeetingFile.parse(url: url, head: "# Dana intro call\n\n## Summary")
        #expect(file.title == "Dana intro call")
        #expect(file.date != nil)
        #expect(MeetingFile.parse(url: url, head: "no heading").title == "Dana Intro")
    }
}

/// Ends the turn while the tool results are being handed over, as ClaudeClient does for a batch
/// that had `done` in it.
@MainActor private final class DoneBackend: VoiceBackend {
    var onEvent: ((LiveEvent) -> Void)?
    func connect(apiKey: String, output: OutputModality, voice: Voice, tools: [[String: Any]], resumeHandle: String?) {}
    func sendAudio(_ pcm16k: Data) {}
    func sendHistory(_ exchanges: [Exchange]) {}
    func sendText(_ text: String) {}
    func endAudioStream() {}
    func sendFrame(_ jpeg: Data) {}
    func sendToolResponses(_ responses: [ToolResponse]) {
        onEvent?(.outputText("Notes is open."))
        onEvent?(.turnComplete)
    }
    func close() {}
}

@MainActor @Suite(.serialized) struct DoneReportsBackTests {
    /// The phone line waited ten minutes for "Open Notes", and every task after it waited too.
    /// Needs a throwaway home folder, because it writes to the log.
    @Test(.enabled(if: ["CFFIXED_USER_HOME", "CI"].contains { ProcessInfo.processInfo.environment[$0] != nil }))
    func aTaskEndedByDoneGetsItsReply() async throws {
        let agent = Agent(), backend = DoneBackend()
        var replies: [String?] = []
        agent.attachForTest(backend) { replies.append($0) }
        backend.onEvent?(.toolCalls([ToolCall(id: "1", name: Toolbox.done, args: ["say": "Notes is open."])]))
        for _ in 0..<40 where replies.isEmpty { try await Task.sleep(nanoseconds: 50_000_000) }
        #expect(replies == ["Notes is open."])
    }
}

@Suite struct ShortReplyTests {
    private func choice(_ reply: String, asked: String = "text Sam that I'm late", acted: Bool = false) -> String {
        ClaudeClient.justTheChoice(in: reply, asked: asked, acted: acted)
    }

    @Test(arguments: [
        "Two Sams on screen, so I need to check which one. Sam Lee or Sam Park?",
        "Two Sams here, so which one: Sam Lee or Sam Park?",
        "Two Sams here, Sam Lee or Sam Park?",
        "Two Sams on screen. Which one: Sam Lee or Sam Park?",
        "Two Sams in his world, but the screen shows only Sam Lee in Messages, and his mom is Sam Park. Sam Lee or Sam Park?",
        "Sam Lee or Sam Park?",
    ]) func aChoiceIsJustTheQuestion(reply: String) {
        #expect(choice(reply) == "Sam Lee or Sam Park?")
    }

    /// Everything here says something he doesn't know yet.
    @Test(arguments: [
        ("Klaus wants Friday at two. Shall I book Friday at two for Klaus?", "text Klaus"),
        ("Two invoices match, $2,400 and $1,100. Which invoice do I pay?", "pay the invoice"),
        ("I can't find Sam in Messages. Which Sam do you mean?", "text Sam"),
        ("Marcus already replied to Sam. Which Sam should hear about it?", "tell Sam"),
        ("Sam called this morning. Which Sam do you mean for the text?", "did sam call"),
        ("The demo moved to Friday. Which one do you want to cancel?", "cancel it"),
        ("It's a product of two functions. Which rule do you think applies to a product?", "help me with this"),
        ("Ample's payment failed. Want me to chase it?", "open the report"),
        ("Which Sam? Sam Lee or Sam Park?", "text Sam"),
        ("Sam Lee, Sam Weber or Sam Park?", "text Sam"),
        ("Marcus's payment failed: Sam Lee or Sam Park?", "text Sam"),
        ("Sam Lee or Sam Park? The text is ready.", "text Sam"),
    ]) func newsBeforeAQuestionStays(reply: String, asked: String) {
        #expect(choice(reply, asked: asked) == reply)
    }

    @Test func aLookupThatFoundNewsIsKept() {
        func after(_ reply: String) -> String { ClaudeClient.justTheChoice(in: reply, asked: "text Sam", acted: false, lookedUp: true) }
        #expect(after("The screen shows only Sam Lee, but his mom is Sam Park. Sam Lee or Sam Park?") == "Sam Lee or Sam Park?")
        let news = "Sam Lee moved to Austin. Sam Lee or Sam Park?"
        #expect(after(news) == news)
    }

    @Test func aBackOfficeRepeatIsMarkedOnlyOnACall() {
        let reply = JarvisLink.Reply(status: "failed", text: "Gmail is down.")
        #expect(Prompt.backOfficeReply(reply).contains("say only what is new") && Prompt.backOfficeReply(reply).hasSuffix("Gmail is down."))
        #expect(!Prompt.backOfficeReply(reply, spoken: false).contains("(silent)"))
    }

    @Test func afterWorkTheWholeReplyStays() {
        let reply = "Sam Lee has the file. Which Sam gets the text?"
        #expect(choice(reply, acted: true) == reply)
    }

    @Test func aWrittenOutSilenceIsSilence() {
        for reply in ["(empty)", "(empty reply)", "[silence]", "*stays silent*", "I'll hold until the rest of the sentence comes through.", "I'll hold off until the full request comes through.", "Still mid-sentence, so I'm staying quiet.", "Say nothing yet.", "(silent)", "Side talk, not for me.", "Side talk, no request for me in it."] {
            #expect(ClaudeClient.isHoldingReply(reply), "\(reply)")
        }
        for reply in ["No.", "Empty.", "Side talk? Or did you want something?", "The side talk at the demo went well.", "(713) 555-0100", "(No reply from Klaus yet)", "Klaus is holding half the order."] {
            #expect(!ClaudeClient.isHoldingReply(reply), "\(reply)")
        }
    }

    @Test func textsToHisPhoneStayShort() {
        let first = "Two meetings today, and Marcus signed the proposal.", more = "The Thursday demo moved to Friday at two, and the calendar is already up to date for everyone on the team."
        let tail = "Nothing else is waiting on you tonight, so you can leave the laptop closed.", question = "Want the notes?"
        #expect(Prompt.textMessage([first, more, tail].joined(separator: " "), asked: "how was my day") == first + " " + more)
        #expect(Prompt.textMessage([first, more, tail, question].joined(separator: " "), asked: "how was my day") == [first, more, question].joined(separator: " "))
        let all = [first, more, tail].joined(separator: " ")
        #expect(Prompt.textMessage(all, asked: "send me the full list") == all)
        #expect(Prompt.textMessage(String(repeating: "word ", count: 60), asked: "how was my day").count == 300)
        #expect(Prompt.textMessage("Two meetings.", asked: "how was my day") == "Two meetings.")
    }
}

@Suite struct StrayClickTests {
    private let calculator = CGRect(x: 285, y: 479, width: 230, height: 408)
    private let textEdit = CGRect(x: 233, y: 158, width: 586, height: 488)
    private var windows: [StrayClick.Window] {
        [.init(pid: 9, layer: 3, frame: CGRect(x: 0, y: 0, width: 1470, height: 956)),
         .init(pid: 1, layer: 0, frame: calculator), .init(pid: 2, layer: 0, frame: textEdit)]
    }

    /// The click that brought TextEdit forward, so the rest of the sum went into it.
    @Test func catchesAClickOnTheWindowBehind() {
        #expect(StrayClick.owner(at: CGPoint(x: 572, y: 636), front: 1, own: 9, windows: windows) == 2)
        #expect(StrayClick.owner(at: CGPoint(x: 490, y: 798), front: 1, own: 9, windows: windows) == nil)
    }

    @Test func leavesMenusTheDockAndTheDesktopAlone() {
        let dock = StrayClick.Window(pid: 5, layer: 20, frame: CGRect(x: 300, y: 600, width: 500, height: 80))
        #expect(StrayClick.owner(at: CGPoint(x: 572, y: 636), front: 1, own: 9, windows: [dock] + windows) == nil)
        #expect(StrayClick.owner(at: CGPoint(x: 1400, y: 900), front: 1, own: 9, windows: windows) == nil)
    }

    @Test func onlyBatchesOfClicksAreChecked() {
        let click = ToolCall(id: "1", name: "click", args: [:]), keys = ToolCall(id: "2", name: "type", args: [:])
        #expect(StrayClick.applies(to: click, in: [click, click]))
        #expect(!StrayClick.applies(to: click, in: [click, keys]))
        #expect(!StrayClick.applies(to: keys, in: [click, click, keys]))
    }
}

@Suite struct ReplyFilterTests {
    @Test func dropsThinkingOutLoud() {
        #expect(ClaudeClient.withoutNarration("Two Sams could match here. I need to ask which one. Sam Lee or Sam Park?") == "Sam Lee or Sam Park?")
        #expect(ClaudeClient.withoutNarration("I'll run it through the calculator. 17 percent of 2340 is 397.8.") == "17 percent of 2340 is 397.8.")
        #expect(ClaudeClient.withoutNarration("WHO FIRST: Sam Lee or Sam Park?") == "Sam Lee or Sam Park?")
        #expect(ClaudeClient.isNarration("I'll send via AppleScript."))
        #expect(ClaudeClient.isNarration("Scratching that means clearing the message field."))
        #expect(!ClaudeClient.isNarration("Checking Marcus's reply now."))
        #expect(!ClaudeClient.isNarration("I'll text you when it's back."))
        #expect(!ClaudeClient.isNarration("Klaus isn't free Thursday."))
        // Only narration left: said as it is, rather than nothing.
        #expect(ClaudeClient.withoutNarration("Let me look him up.") == "Let me look him up.")
    }

    @Test func dropsWhatWasAlreadySaid() {
        #expect(ClaudeClient.unsaid("I'm checking Marcus's reply now.", after: "Checking Marcus's reply now. Reminder's set.", handedOff: false) == "")
        #expect(ClaudeClient.unsaid("Tomorrow: gym at 5:30, Plaid at 8:30.", after: "Checking tomorrow's calendar now.", handedOff: false) == "Tomorrow: gym at 5:30, Plaid at 8:30.")
        #expect(ClaudeClient.unsaid("Couldn't send it, Messages is signed out.", after: "Sending that text to Sam now.", handedOff: false) == "Couldn't send it, Messages is signed out.")
    }

    @Test func onlyAnnouncementsCountAsAnnouncements() {
        for line in ["On it.", "I'm checking today's replies now, and I'll text you the count once it comes back.", "The back office is digging into the positive replies and will text the summary to your number."] {
            #expect(ClaudeClient.announcesWork(line), "\(line)")
        }
        for line in ["I'm checking Marcus's reply now, and Klaus is on your list.", "I'll set it for 5 PM.", "I'll tell you now, it's raining.", "Sorted, it's sent.", "Checking didn't work.", "I'm late for that one."] {
            #expect(!ClaudeClient.announcesWork(line), "\(line)")
        }
    }

    @Test func afterAHandoffOnlyItsQuestionIsSaid() {
        let reply = "On it. I'll dig into the positive replies and text you the summary."
        #expect(ClaudeClient.unsaid(reply, after: "I'll get the back office on it now.", handedOff: true) == "")
        #expect(ClaudeClient.unsaid(reply + " Just this week?", after: "Checking now.", handedOff: true) == "Just this week?")
        #expect(ClaudeClient.unsaid(reply, after: "", handedOff: true) == reply)
    }

    @Test func dropsALoneNoThatAnswersNothing() {
        #expect(ClaudeClient.isStrayAck("No", after: nil))
        #expect(ClaudeClient.isStrayAck("all right.", after: Exchange(heard: "count", said: "It's still pulling the count.")))
        #expect(!ClaudeClient.isStrayAck("No", after: Exchange(heard: "send it", said: "Send it to Sam now?")))
        #expect(!ClaudeClient.isStrayAck("No", after: Exchange(heard: "open slack", said: "Opened.", did: "open_app Slack")))
        #expect(!ClaudeClient.isStrayAck("No, the other one", after: nil))
    }

    @Test func holdingRepliesAreSilence() {
        #expect(ClaudeClient.isHoldingReply("Still catching the rest of that."))
        #expect(ClaudeClient.isHoldingReply("Nothing's clear yet, so I'm waiting for the rest."))
        #expect(!ClaudeClient.isHoldingReply("Sam's waiting for your reply on the proposal."))
        #expect(!ClaudeClient.isHoldingReply("17% of 2,340 is 397.8."))
        #expect(ClaudeClient.isHoldingReply("I'm holding off until the rest of the sentence comes in."))
        #expect(ClaudeClient.isHoldingReply(" — "))
        #expect(!ClaudeClient.isHoldingReply("Okay, I'll hold off on sending that."))
        #expect(ClaudeClient.isHoldingReply("Still talking, so I'm holding."))
        #expect(ClaudeClient.isHoldingReply("This is a fragment, so I'll stay quiet until he finishes."))
    }

    @Test func voiceStopsAtTheWordBudget() {
        let long = "Keep selling yourself for now. You are still learning what closes. Hire a rep once the pitch repeats without you, and give it a quarter."
        #expect(ClaudeClient.fit(long, used: 0, budget: 12) == ("Keep selling yourself for now. You are still learning what closes.", true))
        #expect(ClaudeClient.fit("Done.", used: 39, budget: 40) == ("Done.", false))
        #expect(ClaudeClient.fit("One more thing to say here.", used: 38, budget: 40) == ("", true))
        #expect(ClaudeClient.fit("A very long first sentence with far too many words in it", used: 0, budget: 5).text == "A very long first sentence with far too many words in it")
    }

    @Test func aDecimalPointIsNotTheEndOfASentence() {
        #expect(ClaudeClient.fit("The total comes to $2.4 million. That beats last month by a mile and then some more.", used: 0, budget: 8)
            == ("The total comes to $2.4 million.", true))
        #expect(ClaudeClient.fit("17% of 2,340 is 397.8.", used: 0, budget: 40) == ("17% of 2,340 is 397.8.", false))
    }
}

/// What reaches the voice, with replies streamed word by word as they are live.
@MainActor @Suite struct SpokenReplyTests {
    private let long = "Couldn't open Klaus's email, Gmail kept bouncing me back to the inbox list every single time I tried it. I tried the search bar and the row twice, then the keyboard shortcut as well."
    private let question = "Want me to reply from the phone instead?"

    private func step(_ text: String, _ tool: String, _ input: [String: Any] = [:]) -> [String: Any] {
        ["stop_reason": "tool_use", "content": [["type": "text", "text": text], ["type": "tool_use", "id": "call-\(UUID())", "name": tool, "input": input]]]
    }

    private func spoken(_ replies: [[String: Any]], streamed: Bool = true, midTask: String? = nil) async throws -> [String] {
        let fake = FakeClaude(replies), client = ClaudeClient()
        client.speaks = true
        client.recentActivity = { nil }
        client.route = { _, _, _ in Router.Decision() }
        client.ask = { body, _, onText in
            let reply = fake.answer(body)
            let text = (reply["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined()
            if streamed, !text.isEmpty {
                for (i, word) in text.split(separator: " ").enumerated() { await onText((i == 0 ? "" : " ") + word) }
                if reply["stop_reason"] as? String == "tool_use" { await onText("\n") }
            }
            return reply
        }
        var said: [String] = [], done = false, interrupt = midTask
        client.onVoice = { said.append($0) }
        client.onEvent = { event in
            switch event {
            case .toolCalls(let calls):
                if let words = interrupt { client.submit(Heard(part: words, full: words, final: true, first: false, spoken: true)) }
                interrupt = nil
                Task { @MainActor in client.sendToolResponses(calls.map { ToolResponse(id: $0.id, name: $0.name, body: ["result": "done"], screenshot: nil) }) }
            case .turnComplete: done = true
            default: break
            }
        }
        client.sendNote("check the deal and tell me")
        for _ in 0..<300 where !done { try await Task.sleep(for: .milliseconds(10)) }
        try #require(done)
        client.close()
        return said
    }

    @Test(arguments: [true, false]) func aCutReplyStillAsksItsQuestion(streamed: Bool) async throws {
        let dropped = "After that I went back to the list and tried the next thread down to see whether it was only his."
        let said = try await spoken([FakeClaude.says("\(long) \(dropped) \(question)")], streamed: streamed).joined(separator: " ")
        #expect(said == "\(long) \(question)")
    }

    @Test(arguments: [true, false]) func theQuestionIsAskedWhenItIsWhatGoesOver(streamed: Bool) async throws {
        let said = try await spoken([FakeClaude.says("\(long) Nothing looked urgent. \(question)")], streamed: streamed).joined(separator: " ")
        #expect(said == "\(long) Nothing looked urgent. \(question)")
    }

    @Test func aShortQuestionIsAskedOnce() async throws {
        #expect(try await spoken([FakeClaude.says("Marcus's deal closes Friday. Want a reminder?")]).joined(separator: " ") == "Marcus's deal closes Friday. Want a reminder?")
    }

    @Test func quickStepsAreSilent() async throws {
        let said = try await spoken([step("Checking the deal in the pipeline now.", "look_again"), step("The page is still loading, so I'll wait.", "look_again"), FakeClaude.says("Marcus's deal closes Friday.")])
        #expect(said == ["Marcus's deal closes Friday."])
    }

    @Test(arguments: [true, false]) func aLongTaskGetsOneStatusLine(streamed: Bool) async throws {
        let steps = ["Opening the pipeline.", "Scrolling down.", "Reading the list.", "Still going through the pipeline, it's a long one.", "Nearly there with it."]
        let said = try await spoken(steps.map { step($0, "look_again") } + [FakeClaude.says("Marcus's deal closes Friday.")], streamed: streamed)
        #expect(said == [steps[3], "Marcus's deal closes Friday."])
    }

    /// He gets nothing after the steps, so what came with them was the answer.
    @Test func anAnswerBesideTheLastStepIsStillSaid() async throws {
        #expect(try await spoken([step("Which Sam, Lee or Park?", "look_again"), FakeClaude.says("")]) == ["Which Sam, Lee or Park?"])
    }

    @Test(arguments: [true, false]) func aGoodbyeIsSaidOnce(streamed: Bool) async throws {
        #expect(try await spoken([step("Night then.", Toolbox.endCall), FakeClaude.says("")], streamed: streamed) == ["Night then."])
    }

    /// Done without words of its own ends with the text beside it, once, and not with a plan.
    @Test(arguments: [true, false]) func doneWithoutWordsSaysOnlyAnAnswer(streamed: Bool) async throws {
        func batch(_ text: String, _ tool: String) -> [String: Any] {
            ["stop_reason": "tool_use", "content": [["type": "text", "text": text], ["type": "tool_use", "id": "a", "name": tool, "input": [:] as [String: Any]], ["type": "tool_use", "id": "b", "name": Toolbox.done, "input": [:] as [String: Any]]]]
        }
        #expect(try await spoken([batch("The message field is empty again.", "click")], streamed: streamed) == ["The message field is empty again."])
        #expect(try await spoken([batch("Marcus has the new file.", "ask_jarvis")], streamed: streamed) == ["Marcus has the new file."])
        #expect(try await spoken([batch("I'll open the thread.", "click")], streamed: streamed) == [])
    }

    /// Words written in the same batch as the timer can't know what was set.
    @Test func aTimerIsConfirmedFromItsResult() async throws {
        let batch: [String: Any] = ["stop_reason": "tool_use", "content": [
            ["type": "tool_use", "id": "a", "name": Toolbox.setTimer, "input": ["at": "17:00"]],
            ["type": "tool_use", "id": "b", "name": Toolbox.done, "input": ["say": "Set for five today."]]]]
        #expect(try await spoken([batch, FakeClaude.says("Set for 5 PM tomorrow.")]) == ["Set for 5 PM tomorrow."])
        #expect(try await spoken([batch, FakeClaude.says("")]) == ["Set for five today."])
    }

    @Test(arguments: [true, false]) func onlyTheChoiceIsSpoken(streamed: Bool) async throws {
        #expect(try await spoken([FakeClaude.says("Two Sams on screen, so I need to check. Sam Lee or Sam Park?")], streamed: streamed) == ["Sam Lee or Sam Park?"])
    }

    @Test func aPlanIsNotSaidAsTheAnswer() async throws {
        #expect(try await spoken([step("I'll open the thread.", "click"), FakeClaude.says("")]) == [])
    }

    @Test func aLongAnswerStillStartsEarly() async throws {
        #expect(try await spoken([FakeClaude.says("\(long) Marcus has the rest.")]).count > 1)
    }

    @Test func aLongStatusLineLeavesRoomForTheAnswer() async throws {
        #expect(try await spoken([step("\(long) Nothing else there.", Toolbox.done, ["say": "Marcus's deal closes Friday."])]).last == "Marcus's deal closes Friday.")
    }

    /// The line before an answer often holds most of its words.
    @Test(arguments: [
        ("Checking if Klaus is free Thursday.", "lookup", "Klaus isn't free Thursday."),
        ("Checking whether Marcus replied.", "lookup", "Marcus replied."),
        ("Working out 17 percent of 2340.", "calculate", "17 percent of 2340 is 397.8."),
        ("Sending that text to Sam Park now.", "run_applescript", "Sent to Sam Park."),
        ("Checking Marcus's reply now.", "ask_jarvis", "Klaus is on your list for 4 PM tomorrow."),
        ("Checking Marcus's reply now.", "ask_jarvis", "The back office isn't answering, so I can't check."),
        ("Checking Marcus's reply now.", "ask_jarvis", "I'm assuming you mean tomorrow at four."),
        ("Four has passed, so I'll set that reminder for tomorrow.", "ask_jarvis", "Checking Marcus's reply now."),
    ]) func anAnswerIsNeverTakenForARepeat(status: String, tool: String, answer: String) async throws {
        let heard = ClaudeClient.handoffs.contains(tool) ? [status, answer] : [answer]
        #expect(try await spoken([step(status, tool), FakeClaude.says(answer)]) == heard)
        // Said aloud in a long task, it still doesn't hide the answer.
        let quick = (1...3).map { _ in step("", "look_again") }
        #expect(try await spoken(quick + [step(status, tool), FakeClaude.says(answer)]) == [status, answer])
    }

    @Test func aClosingQuestionMayRepeatTheSentenceBeforeIt() async throws {
        let reply = "Klaus wants Friday at two for the call. Shall I book Friday at two for Klaus?"
        #expect(try await spoken([FakeClaude.says(reply)]).joined(separator: " ") == reply)
    }

    @Test(arguments: [
        ("I'll get the back office on it now.", "On it. I'll dig into the positive replies and text you the summary once it's ready."),
        ("Checking your inbox, calendar and pipeline now.", "On it. I'll tell you what needs you before you sleep."),
        ("Checking Marcus's reply now.", "I'm checking Marcus's reply now."),
        ("Pulling the pipeline now.", "Checking the pipeline now, I'll give you the gist when it lands."),
        ("Checking your inbox now.", "Checking now, back in a moment with anything that needs you."),
        ("Pulling those replies now.", "On it, I'll pull the positive replies, then text it to your number."),
        ("On it, pulling the positive replies now.", "The back office is digging into the positive replies and will text the summary to your number."),
    ]) func aHandoffIsAnnouncedOnce(status: String, again: String) async throws {
        #expect(try await spoken([step(status, "ask_jarvis"), FakeClaude.says(again)]) == [status])
    }

    @Test(arguments: [
        ("Reminder's set for 4 PM to call Klaus, and I'm checking Marcus's reply now.", "Reminder's set for 4 PM to call Klaus."),
        ("Reminder's set for 4 PM, and I'm checking Marcus's reply now. Sam called.", "Reminder's set for 4 PM. Sam called."),
        ("Checking on Marcus's reply now, and your Klaus reminder is set for 4:00 PM today.", "Your Klaus reminder is set for 4:00 PM today."),
        ("Done. Checking Marcus's reply now, and Sam called.", "Done. Sam called."),
        ("Reminder's set for 4 PM, and Marcus already replied.", "Reminder's set for 4 PM, and Marcus already replied."),
        ("Reminder's set for 4 PM, and I'm checking if you want Marcus or Klaus?", "Reminder's set for 4 PM, and I'm checking if you want Marcus or Klaus?"),
        ("Reminder's set for 4 PM, and I'm not checking Marcus.", "Reminder's set for 4 PM, and I'm not checking Marcus."),
    ]) func onlyTheNewHalfIsSaid(reply: String, heard: String) {
        #expect(ClaudeClient.unsaid(reply, after: "Checking Marcus's reply now.", handedOff: true) == heard)
        #expect(ClaudeClient.unsaid(reply, after: "", handedOff: false) == reply)
    }

    @Test(arguments: [
        ("Canberra's the capital. Let me check Marcus's reply.", "Canberra is the capital.", true),
        ("The demo moved to Friday at two.", "The demo moved to Friday.", true),
        ("The demo moved to Friday at two.", "The demo moved to Friday at three.", false),
        ("Checking whether Marcus replied.", "Marcus replied.", false),
        ("Let me see if Marcus replied.", "Marcus replied.", false),
        ("I'll get the demo moved to Friday.", "Demo moved to Friday.", false),
        ("Sam texted Klaus.", "Klaus texted Sam.", false),
        ("Marcus replied.", "Marcus not replied.", false),
        ("Did Marcus reply Friday?", "Marcus reply Friday.", false),
        ("Marcus should call Friday.", "Marcus call Friday.", false),
        ("Done.", "Done.", false),
    ]) func aFactIsToldOnce(heard: String, again: String, dropped: Bool) {
        #expect(ClaudeClient.restates(again, heard) == dropped)
    }

    @Test(arguments: [
        ("The page didn't load, so I'll try opening it in a new way.", true), ("The screen still shows Gmail, so I'll check again.", true),
        ("Chrome isn't changing pages, so I'll ask the back office.", true), ("I'll try again.", true),
        ("Klaus still hasn't replied.", false), ("Marcus says he'll call you again at four.", false),
        ("The page didn't load. Shall I try again?", false), ("Checking the forecast now.", false),
    ]) func aRetryIsNotNews(line: String, retry: Bool) { #expect(ClaudeClient.isRetry(line) == retry) }

    @Test func aFailedLastTryIsStillReported() async throws {
        let failed = "The page didn't load, so I can't see the forecast."
        #expect(try await spoken([step("The page didn't load. I'll try again.", "navigate"), step("The page still didn't load, so I'll try another way.", "navigate"), step("", "wait"), step("The screen still shows Gmail, so I'll try again.", "navigate"), FakeClaude.says(failed)]) == [failed])
    }

    @Test func whichSamComesAlone() {
        let reply = "\"Sam\" could mean more than one contact, and I see Sam Lee in the list, but his mom is Sam Park. I'll ask first. Sam Lee or Sam Park?"
        #expect(ClaudeClient.justTheChoice(in: ClaudeClient.withoutNarration(reply), asked: "text Sam", acted: false) == "Sam Lee or Sam Park?")
        #expect(!ClaudeClient.isNarration("I'll ask Marcus first."))
        #expect(ClaudeClient.isNarration("The lookup didn't settle it, so I'll ask."))
        #expect(ClaudeClient.isNarration("The user wants the typed text removed from the field."))
        #expect(ClaudeClient.isNarration("I'll clear the text from the message box."))
        #expect(ClaudeClient.isNarration("Scratching the typed text from the Slack field."))
        #expect(!ClaudeClient.isNarration("Scratched."))
        #expect(!ClaudeClient.isNarration("The user wants a refund and said it broke."))
        #expect(!ClaudeClient.isNarration("I can't clear the text."))
        #expect(ClaudeClient.withoutNarration("I'll delete the draft.") == "I'll delete the draft.")
        #expect(!ClaudeClient.isNarration("The lookup didn't say, so Klaus may still be waiting."))
    }

    @Test(arguments: [true, false]) func theWordSilentIsNeverSpoken(streamed: Bool) async throws {
        #expect(try await spoken([FakeClaude.says("Klaus wants the call on Friday at eleven, and Marcus asked for his invoice again today. (silent)")], streamed: streamed) == ["Klaus wants the call on Friday at eleven, and Marcus asked for his invoice again today."])
        #expect(try await spoken([step("Checking Klaus's reply now.", "ask_jarvis"), FakeClaude.says("(silent)")], streamed: streamed) == ["Checking Klaus's reply now."])
        #expect("The room went silent (silent film night).".withoutWrittenSilence == "The room went silent (silent film night).")
    }

    @Test func aReasonForSilenceIsNeverSpoken() async throws {
        for streamed in [true, false] {
            #expect(try await spoken([FakeClaude.says("Side talk, not for me.")], streamed: streamed) == [])
            #expect(try await spoken([FakeClaude.says("(silent)")], streamed: streamed) == [])
        }
    }

    @Test(arguments: [
        ("That's everything, and you've already heard it all.", true),
        ("Nothing new from the back office, that matches what I just told you.", true),
        ("Nothing new from Klaus.", false),
        ("Marcus already told Klaus yes.", false),
        ("I already told you about Klaus, but Marcus paid.", false),
        ("You've already heard most of it. Marcus paid $400.", false),
        ("You've already heard the rest. Marcus paid.", false),
    ]) func onlyARepeatWithNoNewsIsOld(reply: String, old: Bool) { #expect(ClaudeClient.saysNothingNew(reply) == old) }

    @Test func nothingNewIsSilentOnlyAfterAnEarlierReport() async throws {
        let fake = FakeClaude([FakeClaude.says("Nothing new there."), FakeClaude.says("Nothing new there."), FakeClaude.says("Nothing new there.")]), client = ClaudeClient()
        client.speaks = true
        client.recentActivity = { nil }
        client.route = { _, _, _ in Router.Decision() }
        client.ask = { body, _, _ in fake.answer(body) }
        var said: [String] = [], turns = 0
        client.onVoice = { said.append($0) }
        client.onEvent = { if case .turnComplete = $0 { turns += 1 } }
        func report(_ status: String) async throws {
            let before = turns
            client.sendText(Prompt.backOfficeReply(.init(status: status, text: "Klaus has not written.")))
            for _ in 0..<300 where turns == before { try await Task.sleep(for: .milliseconds(10)) }
        }
        try await report("completed")
        #expect(said == ["Nothing new there."])
        try await report("completed")
        #expect(said.count == 1)
        try await report("failed")
        #expect(said.count == 2)
    }

    /// News that looks like thinking out loud, each followed by something else worth saying.
    @Test(arguments: [
        "The inbox search came back empty.",
        "Klaus said he'd go via Lookup, the tool his team pays for.",
        "That means the demo is off.",
        "Two invoices match the payment.",
        "Two meetings could move to Friday.",
        "The last step is signing the contract.",
        "The user count is up to forty.",
        "I'll run the report at five.",
        "I'll ask Marcus for the invoice tomorrow.",
        "Let me check the thread, Klaus already said yes.",
        "I'll check the thread, but Klaus already said no.",
        "The user wants a refund.",
        "The screen still says unpaid.",
        "Tell the back office to what, exactly?",
        "Ma kore is Hebrew for what's happening.",
        "I have to ask Thomas for the password first.",
        "Opening hours are nine to five, Saturday first.",
        "Let me know which one.",
        "I'll try again at nine, Gmail is down.",
        "I need to see a doctor's note before the school will move the test.",
    ]) func newsIsNeverTakenForNarration(news: String) async throws {
        let reply = news + " Marcus has the rest of the details."
        for streamed in [true, false] {
            #expect(try await spoken([FakeClaude.says(reply)], streamed: streamed).joined(separator: " ") == reply)
        }
    }

    @Test func droppingNarrationKeepsTheSentenceBesideIt() async throws {
        #expect(try await spoken([FakeClaude.says("It's 397.8. I ran it through the calculator. Want the tip added?")]).joined(separator: " ") == "It's 397.8. Want the tip added?")
    }

    @Test func aDroppedLineDoesNotUseUpTheStatusLine() async throws {
        let said = try await spoken([step("Let me look at the thread first.", "ask_jarvis"), step("Sending Klaus the new time now.", "ask_jarvis"), FakeClaude.says("Done, Klaus has Thursday at two.")])
        #expect(said == ["Sending Klaus the new time now.", "Done, Klaus has Thursday at two."])
    }

    @Test(arguments: [
        "Two Sams could match here: Sam Lee is on screen, but his mom is Sam Park. I need to ask which one. Sam Lee or Sam Park?",
        "WHO FIRST: Sam could be either. Sam Lee or Sam Park?",
    ]) func onlyTheQuestionIsAsked(reply: String) async throws {
        #expect(try await spoken([FakeClaude.says(reply)]).last?.hasSuffix("Sam Lee or Sam Park?") == true)
        #expect(try await !spoken([FakeClaude.says(reply)]).joined().contains("WHO FIRST"))
    }

    @Test func aQuestionAskedMidTaskIsAnsweredAloud() async throws {
        let said = try await spoken([step("Checking the deal in the pipeline now.", "look_again"), step("It's ten past seven, by the way.", "look_again"), FakeClaude.says("Marcus's deal closes Friday.")], midTask: "also what time is it")
        #expect(said.contains("It's ten past seven, by the way."))
    }
}


@Suite struct CalendarRangeTests {
    @Test func readsTheDaysHeAsksAbout() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Chicago")!
        // Wednesday 2026-12-16, 11 PM Central.
        let now = Date(timeIntervalSince1970: 1_797_483_600)
        let day = DateFormatter()
        day.calendar = calendar
        day.timeZone = calendar.timeZone
        day.dateFormat = "yyyy-MM-dd"
        func start(_ word: String?, days: Int? = nil) -> String? {
            CalendarWatch.range(day: word, days: days, now: now, calendar: calendar).map { day.string(from: $0.start) }
        }
        #expect(start(nil) == "2026-12-16")
        #expect(start("tomorrow") == "2026-12-17")
        #expect(start("Friday") == "2026-12-18")
        #expect(start("mon") == "2026-12-21")
        #expect(start("2027-01-05") == "2027-01-05")
        #expect(start("someday") == nil)
        // At 11 PM and at 2 AM "early" means the same coming morning.
        #expect(CalendarWatch.nextNine(after: now, calendar: calendar) == now.addingTimeInterval(10 * 3600))
        #expect(CalendarWatch.nextNine(after: now.addingTimeInterval(3 * 3600), calendar: calendar) == now.addingTimeInterval(10 * 3600))
        let week = CalendarWatch.range(day: "today", days: 7, now: now, calendar: calendar)!
        #expect(day.string(from: week.end) == "2026-12-23")
    }
}


@Suite struct PermissionPromptTests {
    @Test func neverClicksSystemPrompts() {
        let prompt = StrayClick.Window(pid: 50, layer: 25, frame: CGRect(x: 400, y: 300, width: 300, height: 200))
        let notes = StrayClick.Window(pid: 60, layer: 0, frame: CGRect(x: 0, y: 0, width: 1400, height: 900))
        let names: [pid_t: String] = [50: "UserNotificationCenter", 60: "Notes"]
        func hit(_ x: CGFloat, _ y: CGFloat) -> String? {
            StrayClick.prompt(at: CGPoint(x: x, y: y), own: 1, windows: [prompt, notes], name: { names[$0] })
        }
        #expect(hit(500, 400) == "UserNotificationCenter")
        #expect(hit(100, 100) == nil)
    }
}


@Suite struct ScriptTargetTests {
    @Test func findsTheAppsAScriptTalksTo() {
        let script = """
        tell application "Calendar" to get name of calendars
        tell app "Notes"
          tell application "Calendar" to activate
        end tell
        """
        #expect(BackgroundHands.targets(of: script) == ["Calendar", "Notes"])
        #expect(BackgroundHands.targets(of: "return 1 + 1").isEmpty)
    }
}

@MainActor @Suite struct QuietDictationTests {
    @Test(arguments: ["Work mode, text field focused, so I'll type it in.", "Slack's message box is focused, so this reads as dictation.", "I'll type it into the focused field.", "Work mode, text field focused: that's dictation. Typing it in, not sending.", "The text area is focused, so this is dictation for it.", "The text area is focused, so this is the message he's writing.", "The field is focused and this is clearly dictation, so I'll type it in."])
    func explainingDictationIsNeverSaid(line: String) { #expect(ClaudeClient.withoutNarration(line) == "" && ClaudeClient.answer(in: line) == "") }

    @Test(arguments: ["Typed, not sent.", "Nothing's focused. Where does it go?", "Is this dictation?", "Marcus is focused on hiring this month.", "The dictation app crashed.", "Sam's typing a reply."])
    func everythingElseIsStillSaid(line: String) { #expect(ClaudeClient.withoutNarration(line) == line) }

    @Test func hisOwnWordsAreNotReadBack() {
        let typed = "Morning everyone, the numbers from the Tuesday call are in the shared doc now."
        #expect(ClaudeClient.isEcho("Morning everyone.", of: typed) && ClaudeClient.isEcho(typed, of: typed))
        for line in ["Typed, not sent.", "The Tuesday call moved to Friday.", "Are the numbers in?"] { #expect(!ClaudeClient.isEcho(line, of: typed), "\(line)") }
        #expect(!ClaudeClient.isEcho("Done.", of: ""))
    }

    @Test func knowsASendButton() {
        for label in ["Send", "Send now", "Send message", "Post", "send ‪(⌘Enter)‬"] { #expect(Toolbox.isSendButton(label), "\(label)") }
        for label in ["Sent", "Posts", "Search", "Don't send", "Attach", "Emoji"] { #expect(!Toolbox.isSendButton(label), "\(label)") }
    }

    @Test func dictatedWordsCountAndAnOrderToSendDoesNot() {
        #expect(Toolbox.isDictated("morning everyone the numbers are in the doc", typed: "Morning everyone, the numbers are in the doc."))
        #expect(!Toolbox.isDictated("send it", typed: "Morning everyone"))
        #expect(!Toolbox.isDictated("tell them good morning and send it", typed: "Good morning"))
    }
}

/// From real use: a balance read out to the room, "I prove it" met with silence,
/// and a Claude job that never started and was never mentioned.
@MainActor @Suite struct SpokenGuardTests {
    private let balance = "I can't tell what that refers to. Stripe shows $4,310.25 in the business account with $95.40 incoming."

    @Test(arguments: ["$4,310.25 in the account.", "It's 60K dollars.", "About two thousand dollars.", "MRR is 12k.", "Your balance is 4310.", "The code is 448812? The security code is 448812.", "She owes 300 bucks.", "€40 a month."])
    func findsFigures(_ text: String) { #expect(PrivateFigures.has(text)) }

    @Test(arguments: ["PR 44 is merged.", "Three replies came in.", "The call is at 10:30.", "17% of 2,340 is 397.8.", "Revenue is up 12%.", "The account is connected.", "One more thing.", "Add it to your calendar for the 21st."])
    func leavesOtherNumbersAlone(_ text: String) { #expect(!PrivateFigures.has(text)) }

    @Test func onlyAMoneyQuestionAsksForMoney() {
        for words in ["what's my Stripe balance", "how much did we make this week", "check the revenue", "can you read me the invoice amount"] { #expect(PrivateFigures.asksFor(words), "\(words)") }
        for words in ["Biggest expense, but that's not even close", "what's on my calendar", "read this email", "money talks"] { #expect(!PrivateFigures.asksFor(words), "\(words)") }
    }

    @Test func theNewsStaysWithoutTheFigure() {
        #expect(PrivateFigures.hidden(in: "The Ample Services payment of $2,400 failed last night.", sparing: "").text == "The Ample Services payment failed last night.")
        #expect(PrivateFigures.hidden(in: "Marcus paid. The balance is $4,310.25 now.", sparing: "").text == "Marcus paid.")
        #expect(!PrivateFigures.hidden(in: "Add $50 to the list?", sparing: "put 50 dollars for gas on the list").hid)
        for text in [balance, "It's two thousand dollars.", "He paid $5, then $1.2 million more."] { #expect(!PrivateFigures.has(PrivateFigures.hidden(in: text, sparing: "").text), "\(text)") }
    }

    @Test func aReportMayAnswerTheMoneyQuestionHeHandedOff() {
        let asked = Exchange(heard: "what's our Stripe balance", said: "Checking.", did: "ask_jarvis balance")
        #expect(PrivateFigures.wasAsked("", report: true, earlier: [asked]))
        #expect(!PrivateFigures.wasAsked("", report: true, earlier: [asked, Exchange(heard: "BACK OFFICE (completed)", said: "It's $4,310.")]))
        #expect(!PrivateFigures.wasAsked("", report: true, earlier: [Exchange(heard: "any replies", said: "Checking.", did: "ask_jarvis replies")]))
    }

    @Test func aMisheardApprovalIsChecked() {
        let waiting = Exchange(heard: "ok", said: "Right, noted. Nothing goes out until you approve PR 44.")
        #expect(Overheard.check("I prove it ", after: [waiting]) == "Approve PR 44?")
        #expect(Overheard.check("I prove it", after: [Exchange(heard: "x", said: "The copy is waiting on your approval.")]) == "Approve it?")
        #expect(Overheard.check("I prove it", after: []) == nil)
        #expect(Overheard.check("I approve it", after: [waiting]) == nil)
        #expect(Overheard.check("I can prove it to them tomorrow", after: [waiting]) == nil)
    }

    @Test func knowsTalkThatIsNotForJarvis() {
        for words in ["Biggest expense, but that's not even close", "Too busy", "Back to back", "Video"] { #expect(!Overheard.isForJarvis(words), "\(words)") }
        for words in ["open Slack", "what's next", "send it to Sam", "can you check the replies", "Jarvis stop", "remind me at five", "¿Puedes abrir el correo de Roberto por favor?"] { #expect(Overheard.isForJarvis(words), "\(words)") }
    }

    @Test func failuresCountOnlyWhenSaid() {
        #expect(FailedJob.isMentioned(in: "Claude couldn't start, there's no project for that folder."))
        #expect(!FailedJob.isMentioned(in: "Right, leaving it."))
        #expect(!FailedJob.isMentioned(in: "On it."))
        #expect(!FailedJob.isMentioned(in: "T3 wouldn't take that folder, so the back office is on it.", for: "start_claude"))
        #expect(FailedJob.isMentioned(in: "Claude didn't start, so the back office is on it.", for: "start_claude"))
    }

    private func run(_ words: [String], _ replies: [[String: Any]], gap: TimeInterval = 0, error: String? = nil, note: Bool = false) async throws -> (said: [String], shown: [String], asked: Int) {
        let fake = FakeClaude(replies), client = ClaudeClient()
        client.speaks = true
        client.recentActivity = { nil }
        client.route = { _, _, _ in Router.Decision() }
        client.ask = { body, _, onText in
            let reply = fake.answer(body)
            for word in (reply["content"] as? [[String: Any]] ?? []).compactMap({ $0["text"] as? String }).joined().split(separator: " ") { await onText(word + " ") }
            return reply
        }
        var said: [String] = [], shown: [String] = [], turns = 0
        client.onVoice = { said.append($0) }
        client.onPrivate = { shown.append($0) }
        client.onEvent = { event in
            switch event {
            case .toolCalls(let calls):
                Task { @MainActor in client.sendToolResponses(calls.map { ToolResponse(id: $0.id, name: $0.name, body: error.map { ["error": $0] } ?? ["result": "done"], screenshot: nil) }) }
            case .turnComplete: turns += 1
            default: break
            }
        }
        for (i, text) in words.enumerated() {
            client.lastContact = Date().addingTimeInterval(-gap)
            client.submit(Heard(part: text, full: text, final: true, first: true, filler: false, spoken: !note))
            for _ in 0..<300 where turns <= i { try await Task.sleep(for: .milliseconds(10)) }
            try #require(turns > i)
        }
        client.close()
        return (said, shown, fake.requests.count)
    }

    @Test func roomTalkGetsNoAnswerAndNoBalance() async throws {
        let cold = try await run(["Biggest expense, but that's not even close"], [FakeClaude.says(balance)], gap: 250)
        #expect(cold.said.isEmpty)
        let warm = try await run(["Biggest expense, but that's not even close"], [FakeClaude.says(balance)])
        #expect(!warm.said.joined().contains("310") && !warm.said.joined().contains("95"))
        #expect(warm.shown.last?.contains("$4,310.25") == true)
    }

    @Test func aBalanceHeAskedForIsSaid() async throws {
        let result = try await run(["what's my Stripe balance"], [FakeClaude.says("You've got $4,310.25 in Stripe.")], gap: 250)
        #expect(result.said.joined() == "You've got $4,310.25 in Stripe." && result.shown.isEmpty)
    }

    @Test func aReportKeepsItsFiguresOffTheVoice() async throws {
        let result = try await run(["BACK OFFICE (completed), tell the user the gist.\nx"], [FakeClaude.says("Ample's payment of $2,400 failed last night.")], note: true)
        #expect(result.said.joined(separator: " ") == "Ample's payment failed last night. The figure's on screen.")
    }

    @Test func iProveItIsAskedWithoutTheModel() async throws {
        let result = try await run(["is the copy ready", "I prove it"], [FakeClaude.says("Yes. Nothing goes out until you approve PR 44.")])
        #expect(result.said.last == "Approve PR 44?" && result.asked == 1)
    }

    @Test(arguments: ["", "Right, leaving it."]) func aClaudeJobThatDidNotStartIsSaid(reply: String) async throws {
        let result = try await run(["have Claude fix the build"], [FakeClaude.uses("start_claude"), FakeClaude.says(reply)], error: "No T3 Code project matches")
        #expect(result.said.joined(separator: " ").contains("Claude didn't start that job."))
    }

    @Test func aFailureItAlreadyMentionedIsSaidOnce() async throws {
        let result = try await run(["have Claude fix the build"], [FakeClaude.uses("start_claude"), FakeClaude.says("Claude couldn't start, that folder isn't a project.")], error: "No T3 Code project matches")
        #expect(result.said == ["Claude couldn't start, that folder isn't a project."])
    }

    @Test func aStartIsNotAnnouncedBeforeItWorked() async throws {
        var start = FakeClaude.uses("start_claude")
        start["content"] = [["type": "text", "text": "Starting Claude on it now."]] + (start["content"] as! [[String: Any]])
        #expect(try await run(["have Claude fix the build"], [start, FakeClaude.says("Claude couldn't start there.")], error: "no project").said == ["Claude couldn't start there."])
        #expect(try await run(["have Claude fix the build"], [start, FakeClaude.says("Claude's on the build.")]).said == ["Claude's on the build."])
    }

    @Test func aFailedBackOfficeReportIsNeverSilent() async throws {
        let result = try await run(["BACK OFFICE (failed), tell the user the gist.\ntimed out"], [FakeClaude.silence], note: true)
        #expect(result.said == ["Sorry, that back office job failed."])
    }
}
