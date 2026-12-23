import Foundation

/// Short, plain commands Jarvis can do at once on the Mac, with no model call: "open Slack",
/// "volume up", "next song", "new tab". Anything longer or less certain goes to Claude.
enum QuickCommand {
    /// A tool call for what the user said, or nil when Claude should handle it.
    static func parse(_ said: String) -> ToolCall? {
        var text = said.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .components(separatedBy: CharacterSet.letters.union(.decimalDigits).union(.whitespaces).union(CharacterSet(charactersIn: ".'")).inverted)
            .joined(separator: " ")
        // "open slack." keeps its dot out of the name.
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespaces))
        var words = text.split(separator: " ").map(String.init)
        let filler: Set<String> = ["jarvis", "hey", "please", "ok", "okay", "now", "thanks", "thank", "you"]
        while let first = words.first, filler.contains(first) { words.removeFirst() }
        while let last = words.last, filler.contains(last) { words.removeLast() }
        for lead in [["can", "you"], ["could", "you"], ["would", "you"], ["go", "ahead", "and"], ["i", "want", "to"]] where words.starts(with: lead) {
            words.removeFirst(lead.count)
        }
        // "Can you please open Slack"
        while let first = words.first, filler.contains(first) { words.removeFirst() }
        let phrase = words.joined(separator: " ")
        if let fixed = fixed[phrase] { return call(fixed.0, fixed.1) }
        if let timer = Rhythm.spoken(phrase) { return call("set_timer", ["minutes": timer.minutes, "label": timer.label]) }
        guard !words.isEmpty, words.count <= 6 else { return nil }

        // "open slack", "launch the notes app", "switch to chrome", "go to youtube.com"
        for verb in [["open", "up"], ["open"], ["launch"], ["start"], ["switch", "to"], ["go", "to"], ["pull", "up"], ["bring", "up"]] where words.starts(with: verb) {
            var target = Array(words.dropFirst(verb.count))
            if target.first == "the" || target.first == "my" { target.removeFirst() }
            if target.last == "app" || target.last == "application" { target.removeLast() }
            guard !target.isEmpty, target.count <= 3 else { return nil }
            let name = target.joined(separator: " ")
            // Things that need judgment ("open my last email") are not app names.
            guard !target.contains(where: vague.contains) else { return nil }
            // A dot inside a word is an address; the one in "Dr. Smith" isn't.
            if target.contains(where: { $0.range(of: #"\w\.\w"#, options: .regularExpression) != nil }) { return call("navigate", ["url": name.replacingOccurrences(of: " ", with: "")]) }
            if verb == ["go", "to"] { return nil }
            return call("open_app", ["name": name.capitalized])
        }
        return nil
    }

    /// A few words for the caption once it's done.
    @MainActor static func caption(_ call: ToolCall) -> String {
        switch call.name {
        case "open_app": return call.args["name"] as? String ?? "Opened"
        case "navigate": return call.args["url"] as? String ?? "Opened"
        case "system_key": return (call.args["key"] as? String ?? "").replacingOccurrences(of: "_", with: " ").capitalized
        case "hotkey": return call.args["keys"] as? String == "cmd+t" ? "New tab" : "Closed tab"
        case "pause_all": return "Stopped everything. Say \"resume everything\" to undo"
        case "resume_all": return "Resumed"
        case "self_check": return SelfCheck.summary(SelfCheck.run())
        case "set_timer":
            // Says the length back, so a misheard one is caught.
            let label = call.args["label"] as? String ?? "Timer"
            let length = (call.args["minutes"] as? Double).map { " for " + Rhythm.length($0) } ?? ""
            return "Timer set\(length)" + (label == "Timer" ? "" : ": \(label)")
        case "hud": return call.args["on"] as? Bool == true ? "HUD on" : "HUD off"
        case "suit_up": return "Suited up"
        case "forget_last_note": return "Forgotten"
        case "my_stats": return "Stats on the board"
        case "undo_board": return "Undone"
        case "rate_reply": return call.args["good"] as? Bool == true ? "Thumbs up" : "Thumbs down"
        case "walk_mode": return call.args["on"] as? Bool == true ? "Walk mode on" : "Walk mode off"
        case "cancel_timer": return "Timers cancelled"
        default: return call.name.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    /// Tab keys only mean tabs in a browser; elsewhere Command+W closes a window.
    static let browsers: Set<String> = ["com.apple.Safari", "com.google.Chrome", "company.thebrowser.Browser", "org.mozilla.firefox",
                                        "com.brave.Browser", "com.microsoft.edgemac", "com.operasoftware.Opera", "com.vivaldi.Vivaldi"]

    private static func call(_ name: String, _ args: [String: Any]) -> ToolCall {
        ToolCall(id: "local-" + UUID().uuidString, name: name, args: args)
    }

    /// Words that mean the user wants something found or picked, not an app opened.
    private static let vague: Set<String> = ["last", "latest", "new", "recent", "email", "emails", "message", "messages", "file", "folder", "doc", "document",
                                             "tab", "window", "link", "and", "then", "that", "this", "it", "one", "first", "second", "next", "previous", "page", "inbox", "chat", "thread"]

    private static let up: [String: Any] = ["key": "volume_up", "times": 3]
    private static let down: [String: Any] = ["key": "volume_down", "times": 3]
    private static let fixed: [String: (String, [String: Any])] = [
        "volume up": ("system_key", up), "turn it up": ("system_key", up), "turn the volume up": ("system_key", up), "louder": ("system_key", up),
        "turn up the volume": ("system_key", up),
        "volume down": ("system_key", down), "turn it down": ("system_key", down), "turn the volume down": ("system_key", down), "quieter": ("system_key", down),
        "turn down the volume": ("system_key", down), "softer": ("system_key", down),
        "mute": ("system_key", ["key": "mute"]), "unmute": ("system_key", ["key": "mute"]), "mute the sound": ("system_key", ["key": "mute"]),
        "pause the music": ("system_key", ["key": "play_pause"]), "pause music": ("system_key", ["key": "play_pause"]),
        "play music": ("system_key", ["key": "play_pause"]), "resume music": ("system_key", ["key": "play_pause"]), "resume the music": ("system_key", ["key": "play_pause"]),
        "next song": ("system_key", ["key": "next_track"]), "next track": ("system_key", ["key": "next_track"]), "skip this song": ("system_key", ["key": "next_track"]), "skip song": ("system_key", ["key": "next_track"]),
        "previous song": ("system_key", ["key": "previous_track"]), "previous track": ("system_key", ["key": "previous_track"]),
        "last song": ("system_key", ["key": "previous_track"]),
        "brightness up": ("system_key", ["key": "brightness_up", "times": 3]), "brighter": ("system_key", ["key": "brightness_up", "times": 3]),
        "brightness down": ("system_key", ["key": "brightness_down", "times": 3]), "dimmer": ("system_key", ["key": "brightness_down", "times": 3]),
        "new tab": ("hotkey", ["keys": "cmd+t"]), "open a new tab": ("hotkey", ["keys": "cmd+t"]), "open new tab": ("hotkey", ["keys": "cmd+t"]),
        "close tab": ("hotkey", ["keys": "cmd+w"]), "close this tab": ("hotkey", ["keys": "cmd+w"]), "close the tab": ("hotkey", ["keys": "cmd+w"]),
        "go back": ("go_back", [:]), "go forward": ("go_forward", [:]),
        "show desktop": ("show_desktop", [:]), "show the desktop": ("show_desktop", [:]), "show me the desktop": ("show_desktop", [:]),
        "show my desktop": ("show_desktop", [:]),
        "clear the board": ("clear_board", [:]), "clear board": ("clear_board", [:]),
        "clear the screen": ("clear_screen_drawing", [:]), "erase that": ("clear_screen_drawing", [:]), "clear the drawing": ("clear_screen_drawing", [:]),
        "show the board": ("show_board", [:]), "open the board": ("show_board", [:]), "show board": ("show_board", [:]),
        "open board": ("show_board", [:]), "pull up the board": ("show_board", [:]),
        "make the board smaller": ("move_board", ["size": "smaller"]), "smaller board": ("move_board", ["size": "smaller"]),
        "make the board bigger": ("move_board", ["size": "larger"]), "make the board larger": ("move_board", ["size": "larger"]),
        "bigger board": ("move_board", ["size": "larger"]),
        "move the board left": ("move_board", ["side": "left"]), "move the board right": ("move_board", ["side": "right"]),
        "move the board out of the way": ("move_board", ["size": "smaller", "side": "bottom right"]),
        "board out of the way": ("move_board", ["size": "smaller", "side": "bottom right"]),
        "stop everything": ("pause_all", [:]), "pause everything": ("pause_all", [:]), "emergency stop": ("pause_all", [:]),
        "resume everything": ("resume_all", [:]), "unpause": ("resume_all", [:]), "unpause everything": ("resume_all", [:]),
        "run a self check": ("self_check", [:]), "self check": ("self_check", [:]), "health check": ("self_check", [:]),
        "run a health check": ("self_check", [:]),
        "give me a tour": ("tour", [:]),
        "export everything": ("export_everything", [:]), "back up my jarvis data": ("export_everything", [:]),
        "walk mode": ("walk_mode", ["on": true]), "walk mode on": ("walk_mode", ["on": true]),
        "walk mode off": ("walk_mode", ["on": false]), "i'm back": ("walk_mode", ["on": false]),
        "forget that": ("forget_last_note", [:]), "scratch that": ("forget_last_note", [:]),
        "my stats": ("my_stats", [:]), "show my stats": ("my_stats", [:]),
        "undo the board": ("undo_board", [:]), "undo that on the board": ("undo_board", [:]), "put it back on the board": ("undo_board", [:]),
        "good answer": ("rate_reply", ["good": true]), "thumbs up": ("rate_reply", ["good": true]), "nice job": ("rate_reply", ["good": true]),
        "thumbs down": ("rate_reply", ["good": false]), "bad answer": ("rate_reply", ["good": false]),
        "suit up": ("suit_up", [:]), "war room": ("suit_up", [:]),
        "hud on": ("hud", ["on": true]), "show the hud": ("hud", ["on": true]), "show hud": ("hud", ["on": true]),
        "hud off": ("hud", ["on": false]), "hide the hud": ("hud", ["on": false]), "hide hud": ("hud", ["on": false]),
        "cancel the timer": ("cancel_timer", [:]), "cancel timer": ("cancel_timer", [:]), "stop the timer": ("cancel_timer", [:]),
    ]
}
