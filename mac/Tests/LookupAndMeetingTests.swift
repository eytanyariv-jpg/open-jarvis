import Foundation
import Testing
@testable import Jarvis

@MainActor @Suite struct LookupTests {
    @Test func aNameAtTheEndOfASentenceStillMatches() {
        #expect(Knowledge.terms("Tell me about Dana.") == ["tell", "dana"])
        #expect(Knowledge.terms("dana@acme.com") == ["dana@acme.com"])
    }

    @Test(arguments: [("sam", "The same as last time", false), ("sam", "Ask Sam's brother", true), ("ai", "She said it again", false),
                      ("ai", "Notes on AI.", true), ("ad", "Paused the ads today", true), ("dana", "Danas list", true), ("sam", "Same day, then Sam", true)])
    func shortWordsStandAlone(_ word: String, _ text: String, _ found: Bool) {
        #expect((Knowledge.range(of: word, in: text) != nil) == found)
    }

    @Test func notesAnswerAWholeQuestion() throws {
        let notes = JarvisNotes(file: nil)
        try notes.write(title: "Pricing", text: "Dana wants the pool quote by Friday.")
        try notes.write(title: "Same again", text: "Nothing new.")
        #expect(notes.search("what about the pool quote for Dana?").map(\.title) == ["Pricing"])
        #expect(notes.search("sam").isEmpty)
        #expect(notes.search("").count == 2)
    }
}

@Suite struct MeetingFileNameTests {
    @Test func twoMeetingsInOneMinuteKeepTheirFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let meeting = MeetingRecord(title: "Meeting", goal: "Agree a date", started: Date())
        let first = meeting.file(in: folder, using: nil)
        try "first".write(to: first, atomically: true, encoding: .utf8)
        #expect(meeting.file(in: folder, using: first).path == first.path)
        let second = meeting.file(in: folder, using: nil)
        #expect(second.lastPathComponent == (meeting.fileName as NSString).deletingPathExtension + "-2.md")
        #expect(meeting.heading == "MEETING: Meeting\nTHE USER'S GOAL: Agree a date")
    }
}

@Suite struct CommandInputTests {
    /// More than a pipe holds, to a command that never reads it.
    @Test func aCommandThatIgnoresItsInputIsHarmless() async throws {
        let long = String(repeating: "a", count: 1_000_000)
        #expect(try await JarvisLink.run("true", [], input: long, timeout: 20) == "")
        await #expect(throws: ActionError.self) { try await JarvisLink.run("open-jarvis-no-such-command", [], input: long, timeout: 20) }
    }

    @Test func aCommandCanAnswerWhileItReads() async throws {
        let long = String(repeating: "a", count: 1_000_000)
        #expect(try await JarvisLink.run("cat", [], input: long, timeout: 20) == long)
    }
}
