import Foundation
import Testing
@testable import Jarvis

@Suite struct SpokenTimerTests {
    @Test(arguments: [
        ("set a timer for forty-five minutes", 45.0),
        ("set a timer for twenty five minutes", 25),
        ("set a timer for an hour and a half", 90),
        ("set a timer for 2 and a half hours", 150),
        ("set a timer for 1 hour 30 minutes", 90),
        ("set a timer for an hour and 20 minutes", 80),
        ("set a timer for 5 minutes and 30 seconds", 5.5),
        ("set a timer for half an hour", 30),
        ("set a timer for half a minute", 0.5),
        ("give me a 10 minute timer", 10),
        ("10-minute timer", 10),
        ("remind me ninety seconds from now", 1.5),
    ])
    func readsTheWholeLength(_ phrase: String, _ minutes: Double) {
        #expect(Rhythm.spoken(phrase)?.minutes == minutes)
        #expect(QuickCommand.parse(phrase)?.args["minutes"] as? Double == minutes)
    }

    @Test(arguments: [
        ("remind me to call mom in 10 minutes", "Call mom"),
        ("remind me in 5 minutes to go for a run", "Go for a run"),
        ("remind me in 10 minutes that the oven is on", "The oven is on"),
        ("10 minute timer for tea", "Tea"),
        ("set a timer for an hour and a half for the roast", "The roast"),
        ("set a timer for 10 minutes please", "Timer"),
    ])
    func keepsTheLabel(_ phrase: String, _ label: String) {
        #expect(Rhythm.spoken(phrase)?.label == label)
    }

    /// A timer set at once for any of these could be one the user didn't ask for, so Claude handles them.
    @Test(arguments: [
        "cancel my 10 minute timer",
        "cancel the timer for 10 minutes",
        "add 5 minutes to the timer",
        "how much is left on the 10 minute timer",
        "don't set a timer for 10 minutes",
        "remind me every 10 minutes to stretch",
        "remind me 10 minutes before the meeting",
        "set a timer for twenty or thirty minutes",
        "set a timer for 5 to 10 minutes",
        "set 2 timers for 10 minutes",
        "set a timer for 10 minutes and another for 20 minutes",
        "set a timer for three quarters of an hour",
        "make the timer 5 minutes longer",
        "set a timer for 48 hours",
        "set a timer for 0 minutes",
    ])
    func leavesTheRestToClaude(_ phrase: String) {
        #expect(Rhythm.spoken(phrase) == nil)
        #expect(QuickCommand.parse(phrase)?.name != "set_timer")
    }

    @Test @MainActor func saysTheLengthBack() throws {
        let tea = try #require(QuickCommand.parse("set a timer for forty-five minutes for tea"))
        #expect(QuickCommand.caption(tea) == "Timer set for 45 min: Tea")
        let plain = try #require(QuickCommand.parse("set a timer for 90 seconds"))
        #expect(QuickCommand.caption(plain) == "Timer set for 90 sec")
    }
}

/// Days are counted on the calendar, so a 23 or 25 hour day counts once.
@Suite struct ClockChangeTests {
    private func chicago() throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Chicago"))
        return calendar
    }

    @Test func aStreakSurvivesTheClocksGoingForward() throws {
        let calendar = try chicago()
        // Half past midnight, the day after the short day: 24 hours at a time would skip March 14.
        let now = try #require(calendar.date(from: DateComponents(year: 2027, month: 3, day: 15, hour: 0, minute: 30)))
        #expect(Rhythm.streak(["2027-03-15", "2027-03-14", "2027-03-13", "2027-03-12"], until: now, calendar: calendar) == 4)
        #expect(Rhythm.streak(["2027-03-15", "2027-03-13"], until: now, calendar: calendar) == 1)
    }

    @Test func aStreakIsNotLongerWhenTheClocksGoBack() throws {
        let calendar = try chicago()
        let now = try #require(calendar.date(from: DateComponents(year: 2027, month: 11, day: 7, hour: 23, minute: 30)))
        #expect(Rhythm.streak(["2027-11-07", "2027-11-06"], until: now, calendar: calendar) == 2)
        #expect(Rhythm.streak(["2027-11-06"], until: now, calendar: calendar) == 1)
    }

    @Test func barsHaveEachDayOnce() throws {
        let calendar = try chicago()
        for (month, day, hour) in [(3, 15, 0), (11, 7, 23)] {
            let now = try #require(calendar.date(from: DateComponents(year: 2027, month: month, day: day, hour: hour, minute: 30)))
            let days = DashboardData.bars([:], now: now, days: 5, timeZone: calendar.timeZone).map(\.day)
            #expect(days == (0..<5).reversed().map { String(format: "2027-%02d-%02d", month, day - $0) })
        }
    }
}

@MainActor @Suite struct MindMapExportTests {
    @Test func everyNodeSitsUnderItsOwnBranch() throws {
        let map = try Board.item(tool: "show_diagram", args: [
            "title": "Trip", "kind": "mindmap",
            "nodes": [["id": "t", "label": "Trip"], ["id": "f", "label": "Food"], ["id": "s", "label": "Stay"],
                      ["id": "p", "label": "Pizza", "detail": "Friday"], ["id": "h", "label": "Hotel"], ["id": "d", "label": "Deep dish"]],
            "edges": [["from": "t", "to": "f"], ["from": "t", "to": "s"], ["from": "f", "to": "p"], ["from": "s", "to": "h"], ["from": "p", "to": "d"]],
        ])
        #expect(BoardExport.markdown(map) == """
        ## Trip

        - **Trip**
          - Food
            - Pizza: Friday
              - Deep dish
          - Stay
            - Hotel
        """)
    }
}
