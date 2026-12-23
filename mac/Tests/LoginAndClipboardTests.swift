import AppKit
import Foundation
import Testing
@testable import Jarvis

@Suite struct LoginPickTests {
    private let ads = Passwords.Login(id: "1", title: "Google Ads", site: "https://ads.example")
    private let google = Passwords.Login(id: "2", title: "Google", site: "https://google.com")

    /// The site that is checked must belong to the password that is filled.
    @Test func aNameMeansOneLogin() throws {
        #expect(try Passwords.pick("Google", from: [ads, google]) == google)
        #expect(try Passwords.pick("google", from: [ads, google]) == google)
        #expect(try Passwords.pick("ads", from: [ads]) == ads)
    }

    @Test func itNeverGuesses() {
        let more = Passwords.Login(id: "3", title: "Google Cloud", site: nil)
        let twin = Passwords.Login(id: "4", title: "Google", site: "https://google.example")
        #expect(throws: ActionError.self) { try Passwords.pick("goog", from: [ads, more]) }
        #expect(throws: ActionError.self) { try Passwords.pick("Google", from: [google, twin]) }
        #expect(throws: ActionError.self) { try Passwords.pick("Bank", from: []) }
    }
}

@Suite @MainActor struct SavedClipboardTests {
    @Test func aCopiedPictureComesBack() {
        let board = NSPasteboard(name: .init("jarvis-test-" + UUID().uuidString))
        defer { board.releaseGlobally() }
        let picture = Data([1, 2, 3, 4])
        let item = NSPasteboardItem()
        item.setData(picture, forType: .png)
        board.clearContents()
        board.writeObjects([item])
        let saved = SavedClipboard(board)
        board.clearContents()
        board.setString("dictated words", forType: .string)
        saved.restore(to: board)
        #expect(board.data(forType: .png) == picture)
        #expect(board.string(forType: .string) == nil)
    }
}

@Suite struct SmallerFixTests {
    @Test func creditMessagesNameTheRightCompany() {
        let failure = LiveFailure(kind: .billing, detail: "Your credit balance is too low. Go to Plans & Billing to purchase credits.")
        #expect(failure.message(for: .claude).contains("Claude"))
        #expect(!failure.message(for: .claude).contains("Gemini"))
        #expect(failure.message(for: .gemini).contains("Gemini"))
        let limit = LiveFailure(kind: .billing, detail: "Claude's monthly spending limit for Jarvis is used up.")
        #expect(limit.message(for: .claude) == limit.detail)
    }

    @Test func anUnreadableGlossaryIsLeftAlone() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let old = Data([0x4F, 0x53, 0x3A, 0xFF, 0xFE, 0x0A])
        try old.write(to: file)
        #expect(throws: (any Error).self) { try Glossary.add(term: "HQ", meaning: "the office", file: file) }
        #expect(try Data(contentsOf: file) == old)
    }

    @Test func aDotInANameIsNotAnAddress() {
        #expect(QuickCommand.parse("open dr. smith")?.name != "navigate")
        #expect(QuickCommand.parse("open youtube.com")?.args["url"] as? String == "youtube.com")
        #expect(QuickCommand.parse("can you please open slack")?.args["name"] as? String == "Slack")
    }

    @MainActor @Test func plainWordsStayInTheLog() {
        #expect(ImprovementLog.redact("the skateboarding video and risk-management notes") == "the skateboarding video and risk-management notes")
        #expect(!ImprovementLog.redact("use sk_live_abcdefghij and AKIAABCDEFGHIJKLMNOP").contains("abcdefghij"))
        #expect(!ImprovementLog.redact("use AKIAABCDEFGHIJKLMNOP").contains("AKIA"))
    }
}
