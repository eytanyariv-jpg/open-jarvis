import Foundation
import Testing
@testable import Jarvis

/// Anyone can run this app, so its instructions don't guess who the user is.
@MainActor @Suite struct PromptWordingTests {
    @Test func theUserIsNotAssumedToBeAMan() throws {
        let tools = String(decoding: try JSONSerialization.data(withJSONObject: Toolbox.declarations), as: UTF8.self)
        let texts = [Prompt.instruction, tools, Router.prompt, Prompt.fromPhone("Check my calendar", source: "text"), CalendarWatch.nothingEarly]
            + Mode.allCases.map(Prompt.modeRules)
        for text in texts {
            // Things the user might say about someone else.
            var rest = text
            for quote in [#""Tell him""#, #""tell him""#, #""text him""#, #""Who's him?""#] { rest = rest.replacingOccurrences(of: quote, with: "") }
            let found = rest.range(of: #"\b(he|him|his|himself)\b"#, options: [.regularExpression, .caseInsensitive])
            #expect(found == nil, "\(found.map { String(rest[$0.lowerBound...].prefix(80)) } ?? "")")
        }
    }
}
