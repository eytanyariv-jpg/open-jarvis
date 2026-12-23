import Foundation
import Testing
@testable import Jarvis

/// The first request hangs until it is stopped, the way URLSession does; later ones answer.
private final class HangingClaude: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var wasStopped = false
    var requests: Int { lock.withLock { count } }
    var stopped: Bool { lock.withLock { wasStopped } }

    func answer() async throws -> [String: Any] {
        let number = lock.withLock { count += 1; return count }
        guard number == 1 else { return ["stop_reason": "end_turn", "content": [["type": "text", "text": "Sure."]]] }
        do { try await Task.sleep(for: .seconds(20)) } catch {
            lock.withLock { wasStopped = true }
            throw URLError(.cancelled)
        }
        return [:]
    }
}

@MainActor @Suite struct StoppedRequestTests {
    @Test func sayingTheNameKeepsTheCall() async throws {
        let fake = HangingClaude()
        let client = ClaudeClient()
        client.speaks = false
        client.recentActivity = { nil }
        client.route = { _, _, _ in Router.Decision() }
        client.ask = { _, _, _ in try await fake.answer() }
        var closed = false
        var said = ""
        client.onEvent = { event in
            if case .closed = event { closed = true }
            if case .outputText(let text) = event { said += text }
        }
        func until(_ done: () -> Bool) async throws {
            for _ in 0..<500 where !done() { try await Task.sleep(for: .milliseconds(10)) }
            try #require(done())
        }

        client.submit(Heard(part: "tell me a long story", full: "tell me a long story", final: true, first: true, filler: false))
        try await until { fake.requests == 1 }
        client.stopForName()
        try await until { fake.stopped }
        try await Task.sleep(for: .milliseconds(200))
        #expect(!closed)

        client.submit(Heard(part: "make it a short one", full: "make it a short one", final: true, first: true, filler: false))
        try await until { !said.isEmpty || closed }
        #expect(said == "Sure.")
        #expect(!closed)
    }

    @Test(arguments: ["Let me open their calendar.", "I'll ask them first.", "Opening their thread first.", "The user wants their message sent."])
    func thinkingOutLoudIsCaughtInTheNewWording(_ line: String) { #expect(ClaudeClient.isNarration(line)) }
}

@Suite struct MutedMicTests {
    @Test func aMutedMicDoesNotMakeTheRoomLoud() {
        func chunk(_ amplitude: Double) -> Data {
            var data = Data()
            for i in 0..<1600 { withUnsafeBytes(of: Int16(sin(Double(i) * 0.2) * amplitude * 32767).littleEndian) { data.append(contentsOf: $0) } }
            return data
        }
        var detector = SpeechDetector()
        for _ in 0..<50 { detector.hear(chunk(0.006)) }
        #expect(!detector.isSound)
        for _ in 0..<20 { detector.hear(Data(count: 3200)) }
        #expect(!detector.isSound)
        detector.hear(chunk(0.006))
        #expect(!detector.isSound)
        detector.hear(chunk(0.2))
        #expect(detector.isSound)
    }
}

@Suite struct FindAppTests {
    @Test func findsAppsInAFolderOfTheirOwn() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for app in ["Notes.app", "Adobe Photoshop 2026/Adobe Photoshop 2026.app", "Adobe Photoshop 2026/Uninstall Adobe Photoshop 2026.app", "Old/Notes Classic.app"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(app), withIntermediateDirectories: true)
        }
        #expect(Computer.findApp("photoshop", in: [root.path])?.lastPathComponent == "Adobe Photoshop 2026.app")
        #expect(Computer.findApp("notes", in: [root.path])?.lastPathComponent == "Notes.app")
        #expect(Computer.findApp("figma", in: [root.path]) == nil)
    }
}
