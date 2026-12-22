import Foundation
import Testing
@testable import Jarvis

@MainActor @Suite struct ScriptGuardTests {
    @Test(arguments: [
        #"do shell script "ls""#,
        #"do   shell\#tscript "ls""#,
        "do shell ¬\n script \"ls\"",
        #"do (* a (* nested *) note *) shell script "ls""#,
        "do shell -- not a script\n script \"ls\"",
        #"set x to "a \" -- b" & (do shell script "ls")"#,
        #"run script "do sh" & "ell script \"ls\"""#,
        #"load script file "x.scpt""#,
        #"«event sysoexec» "ls""#,
        #"<<event sysoexec>> "ls""#,
        "use framework \"Foundation\"",
        #"tell application "Terminal" to activate"#,
        #"tell application id "com.apple.Terminal" to do script "ls""#,
        #"tell application   "Terminal" to activate"#,
        #"tell application ("Terminal") to activate"#,
        #"tell app "iTerm2" to activate"#,
        #"tell application "/System/Applications/Utilities/Terminal.app" to activate"#,
        #"using terms from application "Terminal""#,
        #"tell application id "com.apple.systempreferences" to activate"#,
        #"tell application "System Events" to keystroke "a""#,
    ])
    func refusesWaysToAShell(_ script: String) {
        #expect(throws: ActionError.self) { try BackgroundHands.check(script, confirmed: true) }
    }

    @Test(arguments: [
        #"tell application "Notes" to make new note with properties {body:"run script notes and do script review"}"#,
        #"tell application "Calendar" to get summary of events of calendar "Airport terminal""#,
        "-- mentions the load script command\ntell application \"Finder\" to get name of home",
        #"tell application "Safari" to get URL of front document"#,
    ])
    func leavesOrdinaryScriptsAlone(_ script: String) throws {
        try BackgroundHands.check(script, confirmed: false)
    }

    @Test func readsAroundCommentsAndStrings() {
        let read = ScriptGuard.read("say \"a -- b\" -- gone\nbeep")
        #expect(read.full == "say \"a -- b\" beep")
        #expect(read.code == "say \"\" beep")
        // Never runs off the end of an unfinished script.
        for text in ["\"", "\"\\", "(*", "(* (*", "(", "-", "«"] { _ = ScriptGuard.read(text) }
    }

    @Test func permissionIsCheckedForAppsNamedById() {
        #expect(BackgroundHands.targets(of: #"tell application id "com.apple.Notes" to activate"#) == ["com.apple.Notes"])
    }
}

@Suite struct SelfCheckTests {
    @Test func checksOnlyTheChosenBackOffice() {
        let claude = SelfCheck.command(usesClaudeCode: true, home: "/Users/x") { $0 == "/Users/x/.local/bin/claude" }
        #expect(claude.ok && claude.name == "claude command")
        let t3 = SelfCheck.command(usesClaudeCode: false, home: "/Users/x") { $0 == "/Users/x/.local/bin/claude" }
        #expect(!t3.ok && t3.name == "t3 command")
    }

    @Test func optionalPartsAreNotFaults() {
        let ok = SelfCheck.Item(name: "Key", ok: true, fix: nil)
        let extra = SelfCheck.Item(name: "Profile", ok: false, fix: "Write it", optional: true)
        #expect(SelfCheck.summary([ok, extra]) == "All 1 checks passed. Optional, not set up: Profile.")
        #expect(SelfCheck.summary([SelfCheck.Item(name: "Mic", ok: false, fix: "Settings"), extra]).hasPrefix("0 of 1 checks passed. Needs fixing: Mic"))
    }
}

@Suite struct CalcEdgeTests {
    @Test func exactAnglesGiveExactAnswers() throws {
        #expect(try Calc.evaluate("sin(180)", degrees: true) == 0)
        #expect(try Calc.evaluate("cos(90)", degrees: true) == 0)
        #expect(try Calc.evaluate("tan(180)", degrees: true) == 0)
        #expect(try Calc.evaluate("sin(pi)") == 0)
        #expect(throws: Calc.Failure.self) { try Calc.evaluate("tan(90)", degrees: true) }
        // Small on purpose, so not rounded away.
        #expect(try Calc.evaluate("sin(1/10^16)") > 0)
    }

    @Test func choosesFromLargeSets() throws {
        #expect(try Calc.evaluate("ncr(200, 2)") == 19_900)
        #expect(try Calc.evaluate("ncr(52, 5)") == 2_598_960)
        #expect(try Calc.evaluate("ncr(1000, 998)") == 499_500)
        #expect(try Calc.evaluate("npr(200, 2)") == 39_800)
        #expect(try Calc.evaluate("ncr(5, 0)") == 1)
        #expect(throws: Calc.Failure.self) { try Calc.evaluate("ncr(3, 5)") }
        #expect(throws: Calc.Failure.self) { try Calc.evaluate("ncr(1.5, 1)") }
        #expect(throws: Calc.Failure.self) { try Calc.evaluate("ncr(1000000000, 500000000)") }
    }
}

@Suite struct DictatedNumberTests {
    @Test func repeatedNumbersStay() {
        #expect(DictationFormat.tidy("call 555 555 0100") == "Call 555 555 0100.")
        #expect(DictationFormat.tidy("the the code is 7 7 2") == "The code is 7 7 2.")
    }
}

@MainActor @Suite struct PausedQueueTests {
    @Test func stoppingAlsoClearsTheLine() async throws {
        var ran: [String] = []
        var finish: ((String?) -> Void)?
        var paused = false
        let server = LocalServer(token: "t0k", isPaused: { paused }) { task, _, done in ran.append(task); finish = done }
        func post(_ id: String, reply: @escaping (Int, [String: Any]) -> Void = { _, _ in }) throws {
            let body = #"{"task":"\#(id)","id":"\#(id)"}"#
            let text = "POST /task HTTP/1.1\r\nauthorization: Bearer t0k\r\ncontent-length: \(body.utf8.count)\r\n\r\n\(body)"
            server.handle(try #require(HTTPRequest(Data(text.utf8))), reply: reply)
        }
        var second: [String: Any]?
        try post("one")
        try post("two") { second = $1 }
        paused = true
        finish?("Stopped.")
        for _ in 0..<100 where second == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(ran == ["one"])
        #expect(second?["status"] as? String == "failed")
        // Nothing left over to start by itself after he resumes.
        paused = false
        try post("three")
        #expect(ran == ["one", "three"])
    }
}
