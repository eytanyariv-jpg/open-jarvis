import Foundation
import Testing
@testable import Jarvis

@Suite struct StudyRoundTests {
    @Test func knownCardsDoNotComeBack() {
        var round = StudyRound(count: 4)
        var shown: [Int] = []
        // Misses card 1 once and card 2 twice.
        var misses = [1: 1, 2: 2]
        while let card = round.current, shown.count < 20 {
            shown.append(card)
            let missed = misses[card, default: 0] > 0
            if missed { misses[card, default: 0] -= 1 }
            round.answer(knewIt: !missed)
        }
        #expect(shown == [0, 1, 2, 3, 1, 2, 2])
        #expect(round.known == 4)
        #expect(StudyRound(count: 0).current == nil)
    }
}

@Suite @MainActor struct FinishedTodoTests {
    @Test func theRecapCountsWhatWasFinishedToday() throws {
        let midnight = Calendar.current.startOfDay(for: Date())
        let old = midnight.addingTimeInterval(-3 * 86400)
        let tasks = JarvisTasks()
        let id = try #require(tasks.add(.todo, "Send the deck", state: .waiting))
        tasks.update(id, state: .done)
        var item = try #require(tasks.items.first)
        #expect(item.finished != nil)
        item.date = old
        #expect(Recap.finished([item], since: midnight) == ["Send the deck"])
        item.finished = old
        #expect(Recap.finished([item], since: midnight).isEmpty)
        tasks.update(id, state: .waiting)
        #expect(tasks.items.first?.finished == nil)
    }

    /// To-dos saved by an earlier version have no such date.
    @Test func olderListsStillOpen() throws {
        let item = JarvisTasks.Item(kind: .todo, title: "Call Sam", state: .done)
        let json = try JSONEncoder().encode(item)
        #expect(!String(decoding: json, as: UTF8.self).contains("finished"))
        #expect(try JSONDecoder().decode(JarvisTasks.Item.self, from: json) == item)
    }
}

@Suite @MainActor struct RepeatedRequestTests {
    @Test func aRepeatedRequestRunsOnce() throws {
        var ran: [String] = []
        var finish: ((String?) -> Void)?
        let server = LocalServer(token: "t0k", isPaused: { false }) { task, _, done in ran.append(task); finish = done }
        var last: [String: Any] = [:]
        func post(_ task: String, id: String) throws {
            let body = "{\"task\":\"\(task)\",\"id\":\"\(id)\"}"
            let text = "POST /task HTTP/1.1\r\nauthorization: Bearer t0k\r\ncontent-length: \(body.utf8.count)\r\n\r\n\(body)"
            server.handle(try #require(HTTPRequest(Data(text.utf8)))) { last = $1 }
        }
        try post("text Sam", id: "1")
        finish?("Which Sam?")
        try post("text Sam", id: "1")
        #expect(ran.count == 1 && last["question"] as? String == "Which Sam?")
        try post("yes", id: "1")
        finish?("Send it now?")
        try post("yes", id: "1")
        #expect(ran.count == 3, "the same answer to a second question still counts")
        finish?("Sent.")
        try post("yes", id: "1")
        #expect(ran.count == 3 && last["reply"] as? String == "Sent.")
    }
}

@Suite @MainActor struct DiagramAndPercentTests {
    @Test func removingHalfOfALoopLeavesNoArrowToItself() throws {
        let nodes = ["a", "b", "c"].map { BoardItem.Node(id: $0, label: $0) }
        let edges = [BoardItem.Edge(from: "a", to: "b"), BoardItem.Edge(from: "b", to: "a")]
        let (_, left, _) = try Board.edit(nodes: nodes, edges: edges, ["remove_nodes": ["b"]])
        #expect(left.isEmpty)
    }

    @Test func percentOf() throws {
        #expect(try Calc.evaluate("15% of 80") == 12)
        #expect(try Calc.evaluate("(10+5)% of 1,200") == 180)
        #expect(throws: Calc.Failure.self) { try Calc.evaluate("of 80") }
    }
}
