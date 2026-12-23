import Foundation
import SwiftUI

/// Tools for the immersion and safety upgrades, kept apart from Toolbox's long lists so changes
/// here don't collide with work there. None of them touch the mouse, keyboard or screen content.
enum ExtraTools {
    static let names: Set<String> = ["celebrate", "pause_all", "resume_all", "self_check", "time_saved", "show_toast",
                                     "set_timer", "cancel_timer", "list_timers", "start_focus", "hud",
                                     "set_quests", "complete_quest", "list_quests", "pin_favorite", "unpin_favorite", "suit_up",
                                     "export_everything", "tour", "walk_mode", "log_decision", "add_word",
                                     "save_procedure", "run_procedure", "forget_last_note", "my_stats", "undo_board", "save_board", "restore_board", "rate_reply", "calendar"]

    private static func number(_ text: String) -> [String: Any] { ["type": "NUMBER", "description": text] }
    private static func flag(_ text: String) -> [String: Any] { ["type": "BOOLEAN", "description": text] }

    private static func string(_ text: String) -> [String: Any] { ["type": "STRING", "description": text] }

    private static func tool(_ name: String, _ description: String, _ properties: [String: Any] = [:], required: [String] = []) -> [String: Any] {
        var declaration: [String: Any] = ["name": name, "description": description, "behavior": "BLOCKING"]
        if !properties.isEmpty {
            var schema: [String: Any] = ["type": "OBJECT", "properties": properties]
            if !required.isEmpty { schema["required"] = required }
            declaration["parameters"] = schema
        }
        return declaration
    }

    static let functions: [[String: Any]] = [
        tool("celebrate", "SCREEN: confetti from the menu bar and a big short line on their screen, with a chime. Use for real wins: a payment or new client landed, a deal closed, a big goal hit, or they ask to celebrate.", [
            "text": string("Two to five words, like \"First $5K month!\""),
        ]),
        tool("pause_all", "KILL SWITCH: stop everything on this Mac now, hang up, and stop taking tasks from the Jarvis phone line on this Mac until they resume. Use when they say stop everything, pause everything, or emergency stop."),
        tool("resume_all", "Undo the kill switch: this Mac takes tasks from the Jarvis phone line again. Use when they say resume everything or unpause."),
        tool("self_check", "Check every key, permission and link Jarvis needs (keys, mic, accessibility, screen recording, voice, back office, t3, phone line) and say what needs fixing. Use when they ask for a self check, health check, or why something isn't working."),
        tool("time_saved", "How much time Jarvis saved them today and this week (a rough estimate from the work it did)."),
        tool("show_toast", "SCREEN: a small card at the top right of their screen for a few seconds. Use to flag something they should glance at without interrupting them, like a finished background job.", [
            "title": string("A few words"), "detail": string("Optional one line"),
        ], required: ["title"]),
        tool("set_timer", "A timer or reminder on this Mac: when it ends it chimes and a card says the label. Use for \"set a timer\", \"remind me in 20 minutes\" (minutes) and \"remind me to call Bob at four\" (at). For a clock time always give at and never work out the minutes yourself. Give minutes or at, not both.", [
            "minutes": number("How long from now, in minutes (0.5 for 30 seconds)"),
            "at": string("Clock time it goes off, 24-hour HH:MM, like 17:00 for five in the afternoon. Without a date it is the next time the clock says that"),
            "date": string("Day for at, YYYY-MM-DD, only when they name one"),
            "label": string("What it's for, a few words"),
        ]),
        tool("cancel_timer", "Cancel timers whose label contains the words, or all of them when empty.", ["label": string("Words from its label")]),
        tool("list_timers", "The timers and focus sessions running and how long each has left."),
        tool("start_focus", "Start a focus session: a timer, Work mode for quiet, and the session counts toward their daily focus streak when it ends. Use when they say focus, deep work, pomodoro or heads down.", [
            "minutes": number("Length, default 25"), "goal": string("What they are focusing on"),
        ]),
        tool("set_quests", "QUESTS: set today's three quests, the three things that matter most today. Do it during the morning brief from their priorities, or when they name them. They show on the HUD; finishing all three sets off confetti.", [
            "quests": ["type": "ARRAY", "items": ["type": "STRING"] as [String: Any], "description": "Up to 3, each starting with a verb, a few words"] as [String: Any],
        ], required: ["quests"]),
        tool("complete_quest", "QUESTS: tick off one of today's quests when they say they did it (or you did it for them).", [
            "quest": string("Words from the quest"),
        ], required: ["quest"]),
        tool("list_quests", "QUESTS: today's quests and which are done."),
        tool("pin_favorite", "Pin a request as a favorite: it shows first on their panel to run again in one click. Use when they say pin that, save that as a favorite, or I do this a lot. Empty means the last thing they asked.", [
            "request": string("The request, in their words"),
        ]),
        tool("unpin_favorite", "Remove pinned favorites whose words match, or all of them when empty.", ["request": string("Words from it")]),
        tool("suit_up", "WAR ROOM: when they say suit up or war room: HUD on, screen glow on, a flourish on screen. Then give them a three-line status: timers, quests, anything waiting."),
        tool("export_everything", "Export their Jarvis notes, to-dos, flashcards and favorites as plain files in a dated folder on their Desktop, and open it. Use when they ask to export or back up their Jarvis data."),
        tool("tour", "When they ask for a tour, the full list or how to use you (not for a plain \"what can you do\"): put a things-to-try card on the board and give a short spoken tour."),
        tool("walk_mode", "Walk mode on or off: they're away from the screen, so you say everything and show nothing. Use when they say they're walking, driving, heading out, or back at the desk.", [
            "on": flag("true when they leave the screen, false when they're back"),
        ], required: ["on"]),
        tool("log_decision", "DECISION LOG: record a decision they just made, with the reason, dated, in their notes under Decisions. Use on your own whenever they decide something about the business; check read_notes \"Decisions\" when they ask what was decided.", [
            "decision": string("The decision, one line"), "why": string("The reason, short"),
        ], required: ["decision"]),
        tool("add_word", "GLOSSARY: remember what one of their words, nicknames or abbreviations means (saved in ~/.config/open-jarvis/glossary.md and known from then on). Use when they explain shorthand or correct what a name means.", [
            "term": string("The word or nickname"), "meaning": string("What it means"),
        ], required: ["term", "meaning"]),
        tool("save_procedure", "PROCEDURES: save a named routine they want done the same way every time (\"my end of day\", \"publish a reel\"), as numbered steps. Saving the same name replaces it.", [
            "name": string("Short name"), "steps": ["type": "ARRAY", "items": ["type": "STRING"] as [String: Any], "description": "The steps in order, each starting with a verb"] as [String: Any],
        ], required: ["name", "steps"]),
        tool("run_procedure", "PROCEDURES: get a saved procedure's steps so you can do them now, in order. Use when they say run, do or start one by name. Empty name lists them.", [
            "name": string("Its name or part of it"),
        ]),
        tool("forget_last_note", "Forget the last thing you wrote in their notes. Use when they say forget that, scratch that, or don't remember that."),
        tool("my_stats", "Their Jarvis stats on a board card: time saved this week, focus streak, quests today, notes, flashcards, favorites. Use when they ask how they're doing or for their stats."),
        tool("calendar", "CALENDAR: their events from every calendar on this Mac (school, Google, iCloud, shared), all-day ones too, with the calendar each is on. Use for any what's on my calendar, am I free, when is question before anything else.", [
            "day": string("today, tomorrow, a weekday like friday, or YYYY-MM-DD. Default today"),
            "days": number("How many days from that day, 1 to 14. Default 1"),
        ]),
        tool("rate_reply", "Their thumbs up or down on your last answer (\"good answer\", \"that was wrong\", \"not helpful\"). Logged for the weekly self-review; then say one short thanks or ask what to fix.", [
            "good": ["type": "BOOLEAN", "description": "true for thumbs up"] as [String: Any], "note": string("What they said was wrong or right, if they said"),
        ], required: ["good"]),
        tool("save_board", "BOARD: save the whole board under a name so it can come back later this session (\"save this as pricing session\").", ["name": string("Short name")], required: ["name"]),
        tool("restore_board", "BOARD: bring back a board saved with save_board. Undo puts the current one back.", ["name": string("Saved name")], required: ["name"]),
        tool("undo_board", "BOARD: undo the last change to the board (a card added, a diagram edit, something removed or cleared). Use when they say undo that, put it back, or bring that back."),
        tool("hud", "Turn the HUD on or off: a small glass strip at the top left of their screen with the time, timers, focus streak and open to-dos.", [
            "on": flag("true to show, false to hide"),
        ], required: ["on"]),
    ]

    /// Set by the agent: a focus session switches to Work mode.
    @MainActor static var onFocus: (() -> Void)?
    /// Set by the agent: the last thing he asked, for "pin that".
    @MainActor static var lastRequest: (() -> String?)?

    @MainActor static func perform(_ call: ToolCall) throws -> String? {
        switch call.name {
        case "celebrate":
            Immersion.shared.celebrate((call.args["text"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(40)) })
            return "Confetti is on their screen. Say one short happy line."
        case "pause_all":
            Pause.set(true)
            return "Everything is stopped and this Mac no longer takes phone tasks. Say only \"Stopped.\""
        case "resume_all":
            Pause.set(false)
            return "Resumed: calls and texts reach this Mac again. Confirm in two words."
        case "self_check":
            return SelfCheck.summary(SelfCheck.run())
        case "time_saved":
            let today = Savings.shared.days[Savings.dayKey(Date())] ?? 0
            return "Roughly \(Savings.format(today)) today and \(Savings.format(Savings.shared.week())) this week."
        case "show_toast":
            guard let title = call.args["title"] as? String, !title.isEmpty else { throw ActionError("Missing title") }
            Toasts.shared.show(title, detail: call.args["detail"] as? String, icon: "sparkles")
            return "Shown. Say nothing more about it."
        case "set_timer":
            let minutes = (call.args["minutes"] as? Double) ?? (call.args["minutes"] as? Int).map(Double.init) ?? 0
            let label = call.args["label"] as? String ?? ""
            if let at = call.args["at"] as? String, !at.isEmpty {
                let ends = try Rhythm.clockTime(at, date: call.args["date"] as? String)
                return Rhythm.confirmation(Rhythm.shared.add(at: ends, label: label))
            }
            guard minutes > 0 else { throw ActionError("Give minutes or a clock time (at)") }
            return Rhythm.confirmation(Rhythm.shared.add(minutes: minutes, label: label))
        case "cancel_timer":
            let gone = Rhythm.shared.cancel((call.args["label"] as? String) ?? "")
            return gone == 0 ? "No timer matched." : "Cancelled \(gone) timer\(gone == 1 ? "" : "s")."
        case "list_timers":
            return Rhythm.shared.describe()
        case "start_focus":
            let minutes = (call.args["minutes"] as? Double) ?? (call.args["minutes"] as? Int).map(Double.init) ?? 25
            guard minutes > 0 else { throw ActionError("Give a length in minutes") }
            let goal = (call.args["goal"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Deep work"
            Rhythm.shared.add(minutes: minutes, label: goal, focus: true)
            onFocus?()
            return "Focus on \"\(goal)\" for \(Rhythm.length(min(max(minutes, 0.25), 24 * 60))); Work mode is on so you stay quiet. Streak now \(Rhythm.shared.streak()) days. Say one short line to start them off."
        case "set_quests":
            let titles = (call.args["quests"] as? [Any])?.compactMap { $0 as? String } ?? []
            guard !titles.isEmpty else { throw ActionError("Missing quests") }
            Daily.shared.setQuests(titles)
            return "Today's quests are set. Mention them in one line."
        case "complete_quest":
            guard let words = call.args["quest"] as? String, !words.isEmpty else { throw ActionError("Missing quest") }
            let result = Daily.shared.complete(words)
            if !result.found { return "No open quest matches. Today's: " + Daily.shared.describe() }
            return result.allDone ? "That was the last quest: confetti is on their screen. Say one proud line." : "Ticked off. Say two words."
        case "list_quests":
            return Daily.shared.describe()
        case "pin_favorite":
            let request = (call.args["request"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? lastRequest?() ?? ""
            guard !request.isEmpty else { throw ActionError("Nothing to pin yet") }
            Daily.shared.pin(request)
            return "Pinned \"\(request)\" to their panel. Say two words."
        case "unpin_favorite":
            let gone = Daily.shared.unpin((call.args["request"] as? String) ?? "")
            return gone == 0 ? "No favorite matched." : "Removed \(gone)."
        case "suit_up":
            Rhythm.shared.hud = true
            Settings.screenGlow = true
            Immersion.shared.celebrate("Suit up")
            return "War room on. Timers: \(Rhythm.shared.describe()) Quests: \(Daily.shared.describe()) Give them a three-line status, starting with \"Suited up.\""
        case "export_everything":
            let folder = try ExportAll.run()
            return "Exported to \(folder.lastPathComponent) on their Desktop; Finder shows it. Say it in a few words."
        case "tour":
            return Tour.show()
        case "walk_mode":
            guard let on = call.args["on"] as? Bool else { throw ActionError("Missing on") }
            Settings.walkMode = on
            return on ? "Walk mode on: from now, say everything and show nothing. Confirm in three words." : "Walk mode off: the screen and board are back. Two words."
        case "log_decision":
            guard let decision = call.args["decision"] as? String, !decision.isEmpty else { throw ActionError("Missing decision") }
            let line = Glossary.decisionLine(decision, why: call.args["why"] as? String, on: Date())
            try JarvisNotes.shared.write(title: "Decisions", text: line)
            return "Logged. Say nothing about it."
        case "add_word":
            guard let term = call.args["term"] as? String, !term.isEmpty, let meaning = call.args["meaning"] as? String, !meaning.isEmpty else {
                throw ActionError("Missing term or meaning")
            }
            try Glossary.add(term: term, meaning: meaning)
            return "Remembered. Say two words."
        case "save_procedure":
            guard let name = (call.args["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
                  let steps = (call.args["steps"] as? [Any])?.compactMap({ $0 as? String }), !steps.isEmpty else { throw ActionError("Missing name or steps") }
            let title = "Procedure: " + name
            let body = steps.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
            try JarvisNotes.shared.write(title: title, text: body, replacing: true)
            return "Saved \"\(name)\" with \(steps.count) steps. Say it in a few words."
        case "run_procedure":
            if let warning = JarvisNotes.shared.warning { throw ActionError(warning) }
            let all = JarvisNotes.shared.notes.filter { $0.title.hasPrefix("Procedure: ") }
            let wanted = (call.args["name"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            guard !wanted.isEmpty else { return all.isEmpty ? "No procedures saved." : "Saved procedures: " + all.map { String($0.title.dropFirst(11)) }.joined(separator: ", ") }
            guard let found = all.first(where: { $0.title.localizedCaseInsensitiveContains(wanted) }) else {
                return "No procedure called \(wanted). Saved: " + (all.isEmpty ? "none" : all.map { String($0.title.dropFirst(11)) }.joined(separator: ", "))
            }
            return "Do these steps now, in order, then tell them in one line that \(found.title.dropFirst(11)) is done:\n" + found.text
        case "forget_last_note":
            guard let gone = try JarvisNotes.shared.forgetLast() else { return "There are no notes to forget." }
            return "Forgot: \(gone.prefix(80)). Say \"Forgotten.\""
        case "my_stats":
            let quests = Daily.shared.current()
            let bullets = [
                "Time saved this week: \(Savings.format(Savings.shared.week()))",
                "Focus streak: \(Rhythm.shared.streak()) day\(Rhythm.shared.streak() == 1 ? "" : "s")",
                "Quests today: \(quests.filter(\.done).count) of \(quests.count)",
                "Notes: \(JarvisNotes.shared.notes.count), flashcards: \(StudyDecks.shared.cards.count), due: \(StudyDecks.shared.due().count)",
                "Pinned favorites: \(Daily.shared.favorites.count)",
            ]
            Board.shared.add(BoardItem(title: "Your Jarvis stats", content: .card(kind: "info", body: nil, bullets: bullets, stat: Savings.format(Savings.shared.week()))))
            return "On the board: " + bullets.joined(separator: "; ") + ". Say the one that stands out in a sentence."
        case "calendar":
            if call.args["early_only"] as? Bool == true { return CalendarWatch.shared.earlyEvents() }
            return CalendarWatch.shared.events(day: call.args["day"] as? String, days: (call.args["days"] as? NSNumber)?.intValue)
        case "rate_reply":
            guard let good = call.args["good"] as? Bool else { throw ActionError("Missing good") }
            ImprovementLog.shared.rated(good, note: call.args["note"] as? String)
            Toasts.shared.show(good ? "Thanks, noted" : "Noted, I'll learn from it", icon: good ? "hand.thumbsup.fill" : "hand.thumbsdown.fill", tint: good ? Color.green : Color.orange, seconds: 2)
            return good ? "Logged a thumbs up." : "Logged a thumbs down. Ask in a few words what you should have done."
        case "save_board":
            guard let name = call.args["name"] as? String else { throw ActionError("Missing name") }
            return try Board.shared.save(as: name)
        case "restore_board":
            guard let name = call.args["name"] as? String else { throw ActionError("Missing name") }
            return try Board.shared.restore(name)
        case "undo_board":
            return Board.shared.undo() ? "The board is back the way it was. Two words." : "Nothing on the board to undo."
        case "hud":
            guard let on = call.args["on"] as? Bool else { throw ActionError("Missing on") }
            Rhythm.shared.hud = on
            return on ? "HUD is up at the top left." : "HUD hidden."
        default:
            return nil
        }
    }
}

/// His shorthand, and decision lines for the log.
enum Glossary {
    static func decisionLine(_ decision: String, why: String?, on date: Date) -> String {
        let why = why?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return "- \(Savings.dayKey(date)): \(decision.trimmingCharacters(in: .whitespacesAndNewlines))" + (why.isEmpty ? "" : " (why: \(why))")
    }

    /// The glossary with the term set to the meaning, replacing an earlier line for the same term.
    static func updated(_ text: String, term: String, meaning: String) -> String {
        let term = term.trimmingCharacters(in: .whitespacesAndNewlines)
        var lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            .filter { !$0.lowercased().hasPrefix(term.lowercased() + ":") }
        lines.append("\(term): \(meaning.trimmingCharacters(in: .whitespacesAndNewlines))")
        return lines.joined(separator: "\n") + "\n"
    }

    static func add(term: String, meaning: String, file: URL = Settings.glossaryFile) throws {
        // One that is there but can't be read must not be replaced by a single line.
        let old = try FileManager.default.fileExists(atPath: file.path) ? String(contentsOf: file, encoding: .utf8) : ""
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try updated(old, term: term, meaning: meaning).write(to: file, atomically: true, encoding: .utf8)
    }
}
