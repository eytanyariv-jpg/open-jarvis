import AppKit
import ApplicationServices

/// What Gemini can do on this Mac: the declarations it sees, and the code behind them.
@MainActor
final class Toolbox {
    let computer = Computer()
    private let overlay: Overlay
    /// Display area of the screenshot the model is looking at; its coordinates refer to this.
    var bounds = CGDisplayBounds(CGMainDisplayID())
    /// The screen right before the running action.
    private var before: [UInt8]?
    /// What was typed last and where, to tell whether a message has left its box.
    private var typed: (text: String, field: AXUIElement)?

    /// An answer from Jarvis's back office, which comes back long after ask_jarvis returned.
    var onJarvisReply: ((JarvisLink.Reply) -> Void)?
    var onJarvisHandoff: ((String) -> Void)?
    var onToolsListed: (([Tools.Server]) -> Void)?
    var onModeChanged: ((Mode) -> Void)?
    /// Meeting mode on (with an optional title and goal) or off; the agent runs it.
    var onMeeting: ((Bool, String?, String?) -> Void)?
    private let background = BackgroundHands()

    init(overlay: Overlay) { self.overlay = overlay }

    // MARK: Declarations

    private static func number(_ text: String) -> [String: Any] { ["type": "NUMBER", "description": text] }
    private static func string(_ text: String) -> [String: Any] { ["type": "STRING", "description": text] }
    private static func flag(_ text: String) -> [String: Any] { ["type": "BOOLEAN", "description": text] }
    private static let x: [String: Any] = ["type": "NUMBER"]
    private static let y = x

    private static func tool(_ name: String, _ description: String, _ properties: [String: Any] = [:], required: [String] = []) -> [String: Any] {
        // BLOCKING: each step depends on seeing the result of the one before.
        var declaration: [String: Any] = ["name": name, "description": description, "behavior": "BLOCKING"]
        if !properties.isEmpty {
            var schema: [String: Any] = ["type": "OBJECT", "properties": properties]
            if !required.isEmpty { schema["required"] = required }
            declaration["parameters"] = schema
        }
        return declaration
    }

    /// Handled by the agent, which owns the connection.
    static let endCall = "end_call"
    static let setTimer = "set_timer"
    /// Ends the turn with the batch it rides in, so a certain task costs no extra model call to report it.
    static let done = "done"
    /// These only look or point and leave the mouse and keyboard alone.
    static let handsOff: Set<String> = Set<String>(["move_board", "lookup", "claude_threads", "read_thread", "start_claude", "message_thread", "t3_tool", "brainstorm_ideas", "clear_ideas", "meeting_notes", "meetings", "show_board", "update_diagram", "review_due", "mark_card", "daily_recap", "export_board", "draw_on_screen", "clear_screen_drawing", "show_card", "show_diagram", "show_flashcards", "show_steps", "focus_step", "calculate", "focus_node", "clear_board", "take_note", "read_notes", "add_todo", "log_lesson", "highlight", "look_again", "save_screenshot", "wait", "find_login", "app_elements", "press_element", "set_text", "app_keys", "run_applescript", "recall", "ask_jarvis", "jarvis_status", "my_tools", "set_mode", endCall, done]).union(ExtraTools.names)
    /// After these the screen is the same, so another picture of it would only cost time and tokens.
    static let changesNothing: Set<String> = Set<String>(["move_board", "lookup", "claude_threads", "read_thread", "brainstorm_ideas", "clear_ideas", "meeting_notes", "meetings", "show_board", "update_diagram", "review_due", "mark_card", "daily_recap", "export_board", "draw_on_screen", "clear_screen_drawing", "show_card", "show_diagram", "show_flashcards", "show_steps", "focus_step", "calculate", "focus_node", "clear_board", "take_note", "read_notes", "add_todo", "log_lesson", "highlight", "save_screenshot", "key_down", "key_up", "find_login", "app_elements", "press_element", "set_text", "app_keys", "run_applescript", "recall", "ask_jarvis", "jarvis_status", "my_tools", "set_mode", endCall, done]).union(ExtraTools.names)

    private static let chatApps: Set<String> = [
        "com.tinyspeck.slackmacgap", "com.apple.MobileSMS", "com.apple.mail", "com.microsoft.Outlook", "com.microsoft.teams2",
        "com.hnc.Discord", "net.whatsapp.WhatsApp", "ru.keepcoder.Telegram", "com.readdle.SparkDesktop",
    ]

    /// A key that sends or deletes, lined up behind other steps. If one of those missed, it would
    /// hit the wrong thing, so it waits until Jarvis has seen the screen.
    static func needsALook(_ call: ToolCall, app: String?) -> Bool {
        let inChat = chatApps.contains(app ?? "")
        if call.name == "type" { return inChat && call.args["press_enter"] as? Bool == true }
        guard ["press_key", "hotkey"].contains(call.name), let text = (call.args["key"] ?? call.args["keys"]) as? String,
              let combo = try? Keys.parse(text) else { return false }
        if ["backspace", "forwarddelete"].contains(combo.key) { return true }
        return combo.key == "enter" && (inChat || combo.modifiers.contains { ["cmd", "ctrl"].contains($0) })
    }

    /// Where Return sends what was typed: a chat app, or a chat site open in a browser. A search
    /// field in either one isn't a message.
    static func isChat(app: String?, page: URL?, window: String?, field: String?) -> Bool {
        if field?.range(of: #"\b(search|find|jump to|address)\b"#, options: [.regularExpression, .caseInsensitive]) != nil { return false }
        if chatApps.contains(app ?? "") { return true }
        guard let page, let host = page.host?.lowercased() else {
            // No address to read: the tab's title has to do.
            guard let app, QuickCommand.browsers.contains(app) else { return false }
            return window?.range(of: #"(^|[-|\u{2013}] |\) )(Slack|WhatsApp|Messenger|Telegram|Discord|Google Chat|Gmail|Microsoft Teams)\b"#, options: .regularExpression) != nil
        }
        func isAt(_ domain: String) -> Bool { host == domain || host.hasSuffix("." + domain) }
        if ["app.slack.com", "web.whatsapp.com", "messenger.com", "chat.google.com", "mail.google.com", "web.telegram.org", "teams.microsoft.com", "teams.live.com", "messages.google.com"].contains(where: isAt) { return true }
        return [("facebook.com", "/messages"), ("discord.com", "/channels"), ("instagram.com", "/direct"), ("linkedin.com", "/messaging"), ("x.com", "/messages"), ("x.com", "/i/chat")]
            .contains { isAt($0.0) && page.path.hasPrefix($0.1) }
    }

    static func isChatInFront() async -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication else { return false }
        let pid = app.processIdentifier
        let (focus, page) = await Task.detached { (UIElements.focus(pid: pid), UIElements.focusedPage(pid: pid)) }.value
        return isChat(app: app.bundleIdentifier, page: page, window: focus.window, field: focus.field)
    }

    static let notSent = "Not sent: they were dictating and didn't say to send it. Leave the text where it is and say nothing."

    /// About one time in ten, words he dictated into Slack were also sent, without him asking. When
    /// what was typed is nearly all he said, and the rest of it isn't "send", Return doesn't go through.
    static func sendsDictation(_ call: ToolCall, inChat: Bool, heard: String, typed: String) -> Bool {
        var typed = typed
        switch call.name {
        case "type":
            guard inChat, call.args["press_enter"] as? Bool == true else { return false }
            typed += " " + (call.args["text"] as? String ?? "")
        case "press_key", "hotkey", "app_keys":
            guard let text = (call.args["key"] ?? call.args["keys"]) as? String, let combo = try? Keys.parse(text), combo.key == "enter", !combo.modifiers.contains("shift"),
                  inChat || call.name == "app_keys" || !combo.modifiers.isEmpty else { return false }
        default: return false
        }
        return isDictated(heard, typed: typed)
    }

    /// What was typed is nearly all he said, and the rest of it isn't "send".
    static func isDictated(_ heard: String, typed: String) -> Bool {
        func plain(_ text: String) -> [String] { text.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init) }
        let said = plain(heard), written = Set(plain(typed)), rest = said.filter { !written.contains($0) }
        return said.count >= 3 && !written.isEmpty && Double(rest.count) <= 0.35 * Double(said.count)
            && Set(rest).isDisjoint(with: ["send", "sent", "submit", "post", "reply", "enter", "return", "tell", "text", "message", "search", "find", "go", "hit", "ship"])
    }

    /// Whether the picture goes along after a step. A picture costs the model about 2,000 tokens
    /// and a few hundred ms per call; after keys, typing or opening an app the elements list
    /// already says what is on screen. Pointer steps, a failed step and windows with under 8 readable
    /// controls (besides the menu bar) still need it, and look_again always gets one.
    static func needsPicture(after call: ToolCall, elements: Int, failed: Bool) -> Bool {
        if failed || elements < 8 { return true }
        return !["open_app", "press_key", "hotkey", "type", "press_element", "set_text", "app_keys", "wait"].contains(call.name)
    }

    /// Sent along with the prompt on every turn and tool step, hence the short wording.
    static let functions: [[String: Any]] = coreFunctions + ExtraTools.functions

    private static let coreFunctions: [[String: Any]] = [
        tool("click", "Left click.", ["x": x, "y": y], required: ["x", "y"]),
        tool("double_click", "Double click. Use to open files in Finder or select a word.", ["x": x, "y": y], required: ["x", "y"]),
        tool("triple_click", "Triple click. Use to select a line or paragraph.", ["x": x, "y": y], required: ["x", "y"]),
        tool("right_click", "Right click. Use for context menus.", ["x": x, "y": y], required: ["x", "y"]),
        tool("middle_click", "Middle click. Use to open a link in a new tab.", ["x": x, "y": y], required: ["x", "y"]),
        tool("move", "Move the pointer. Use to reveal hover controls.", ["x": x, "y": y], required: ["x", "y"]),
        tool("mouse_down", "Press and hold the left button.", ["x": x, "y": y]),
        tool("mouse_up", "Release the left button.", ["x": x, "y": y]),
        tool("drag_and_drop", "Drag from x, y to the destination.", [
            "x": x, "y": y, "destination_x": x, "destination_y": y,
        ], required: ["x", "y", "destination_x", "destination_y"]),
        tool("scroll", "Scroll the area under x, y.", [
            "x": x, "y": y,
            "direction": ["type": "STRING", "enum": ["up", "down", "left", "right"]] as [String: Any],
            "amount": number("Points, default 500, about half a screen"),
        ], required: ["direction"]),
        tool("type", "Type text into the focused field. With x and y it clicks there first.", [
            "text": string("Exactly the text to type"), "x": x, "y": y,
            "clear_first": flag("Replace what the field contains"),
            "press_enter": flag("Press Return after. Submits forms and sends messages."),
        ], required: ["text"]),
        tool("press_key", "Press one key: enter, tab, escape, backspace, arrows, f5...", [
            "key": string("Key name"), "times": number("Default 1"),
        ], required: ["key"]),
        tool("hotkey", "Press a macOS shortcut. ctrl+left and ctrl+right move between Spaces and full screen apps.", ["keys": string("Like cmd+c or cmd+shift+t")], required: ["keys"]),
        tool("system_key", "Volume, brightness and playback.", [
            "key": ["type": "STRING", "enum": Computer.systemKeys.keys.sorted()] as [String: Any], "times": number("Default 1"),
        ], required: ["key"]),
        tool("key_down", "Hold a key until key_up. Use for shift-clicking several items.", ["key": string("Key name")], required: ["key"]),
        tool("key_up", "Release a held key.", ["key": string("Key name")], required: ["key"]),
        tool("wait", "Wait. Use when the screen is still loading.", ["seconds": number("0.5 to 10")], required: ["seconds"]),
        tool("look_again", "See the screen again without acting. Use when it may have changed by itself.", [
            "display": number("Number of the display to switch to, from 1"),
        ]),
        tool("save_screenshot", "Save a screenshot as a file for the user, cropped to one part of the screen if you give its edges. Use when they ask for a screenshot.", [
            "left": x, "top": y, "right": x, "bottom": y,
        ]),
        tool("open_app", "Open a Mac app or bring it to the front.", ["name": string("App name")], required: ["name"]),
        tool("show_desktop", "Go to the Mac's desktop, from full screen apps too. Use when the user wants to go back to the desktop. Closes nothing."),
        tool("navigate", "Open a web address, in the browser they name or else the default one.", ["url": string("http or https address"), "browser": string("Only when they name one, like Safari or Chrome")], required: ["url"]),
        tool("go_back", "Back, in a browser or Finder."),
        tool("go_forward", "Forward, in a browser or Finder."),
        tool("highlight", "Draw a box on screen without clicking. Use when the user asks where something is or how to do it themselves.", [
            "x": number("Center"), "y": number("Center"), "width": x, "height": y, "label": string("A few words"),
        ], required: ["x", "y"]),
        tool("ask_jarvis", "Hand a job to Jarvis's back office, the agent with the user's projects, email, notes, routines and code. Use for anything slow, outside this screen, or that needs those systems. Returns at once; the answer arrives later as a message from the back office.", [
            "task": string("The job in the user's words, with every detail they gave"),
        ], required: ["task"]),
        tool("jarvis_status", "Check on the job the back office is working on, or read its latest answer again."),
        tool("start_claude", "CODE: start a new coding agent (Claude Code, or Codex) in a T3 project and give it the job: build, fix, research, write. You write the prompt for them: clear goal, context they gave, what done looks like. Returns the thread id at once; the agent works on its own. Use instead of ask_jarvis when they want Claude to do something in a specific repo or folder.", [
            "project": string("Project folder on the Mac, like ~/code/my-app or ~/jarvis-home, or a T3 project id"),
            "prompt": string("The full prompt for the agent"),
            "title": string("Optional short thread title"),
            "provider": string("Optional provider id, like codex; pass with model"),
            "model": string("Optional model slug"),
        ], required: ["project", "prompt"]),
        tool("claude_threads", "CODE: list a T3 project's agent threads with their status (working, idle, needs input).", [
            "project": string("Project folder or id"),
        ], required: ["project"]),
        tool("read_thread", "CODE: read an agent thread's status and latest answer.", ["thread": string("Thread id")], required: ["thread"]),
        tool("message_thread", "CODE: send a follow-up to an agent thread, or answer the question it asked. Returns at once; the reply arrives later.", [
            "thread": string("Thread id"), "message": string("The message"),
        ], required: ["thread", "message"]),
        tool("t3_tool", "T3: call any of the T3 Code server's tools directly: t3_project_create {title, workspaceRoot}, t3_project_list {}, t3_thread_search {query}, schedule_task {projectId, prompt, schedule, enabled} (routines; create with enabled:false unless they say turn it on), list_scheduled_tasks {}, t3_workflow, t3_mcp_servers_read {}, t3_mcp_server_update (add a connector). Falls back to the back office if this Mac's t3 is too old.", [
            "name": string("Tool name"),
            "args_json": string("Arguments as a JSON object"),
        ], required: ["name"]),
        tool("app_elements", "BACKGROUND: list an app's buttons, fields and text by number without bringing it to the front. Opens it hidden if needed. Then use press_element or set_text.", [
            "app": string("App name, like Messages, Notes, Slack, Safari"),
        ], required: ["app"]),
        tool("press_element", "BACKGROUND: press element number n from the last app_elements, without the mouse.", [
            "n": ["type": "INTEGER", "description": "Element number"],
        ], required: ["n"]),
        tool("set_text", "BACKGROUND: write text into field number n from the last app_elements, without the keyboard.", [
            "n": ["type": "INTEGER", "description": "Field number"],
            "text": string("The text"),
            "append": ["type": "BOOLEAN", "description": "Add to what is there instead of replacing it"],
        ], required: ["n", "text"]),
        tool("app_keys", "BACKGROUND: send keys or typed text to one app while it stays behind other windows, like return to send or cmd+n.", [
            "app": string("App name"),
            "keys": string("A key or combo like return or cmd+n"),
            "text": string("Text to type"),
        ], required: ["app"]),
        tool("run_applescript", "BACKGROUND: run AppleScript to drive an app without its window: Messages, Mail, Notes, Calendar, Reminders, Safari, Chrome, Finder, Music, System Events. Returns its result.", [
            "script": string("The AppleScript source"),
            "confirmed": ["type": "BOOLEAN", "description": "True only when the user asked for or approved sending or deleting"],
        ], required: ["script"]),
        tool("recall", "Search what the user did on this Mac (apps and window titles, last 30 days). Empty query summarizes.", [
            "query": string("Words to look for, like a person, project, site or file"),
            "days": ["type": "INTEGER", "description": "How many days back, 1 to 30"],
        ]),
        tool("lookup", "Look up what you know about the user's life and business: people, clients, deals, projects, places, plans, preferences, decisions. Searches their shared brain, their memory notes, profile, meeting prep and transcripts, your notes and past calls, plus any company memory that is connected, all at once in about a second. Use it before asking them anything about their own world, and before ask_jarvis for facts.", [
            "query": string("A few words, like a name, company, project or topic"),
        ], required: ["query"]),
        tool("find_login", "Find logins in the user's 1Password by name or site. Returns names only, never passwords.", [
            "query": string("Site or name, like stripe or gmail"),
        ]),
        tool("fill_login", "Type the username or password of a 1Password login into the field that has the cursor. You never see the value. Only for the user's own accounts, on the real site.", [
            "item": string("The login's name from find_login"),
            "field": string("username or password"),
        ], required: ["item", "field"]),
        tool("show_card", "BOARD: pull up an info card on the board window next to their work. Use on your own whenever a key fact, number, idea, risk or summary is worth seeing, in brainstorms and study too.", [
            "title": string("A few words"),
            "body": string("One to three short sentences"),
            "bullets": ["type": "ARRAY", "items": ["type": "STRING"], "description": "Up to 8 short points"] as [String: Any],
            "stat": string("One big number or figure, like $42K MRR"),
            "kind": string("info, idea, stat, warning or quote"),
        ], required: ["title"]),
        tool("show_diagram", "BOARD: draw a diagram on the board. flow = steps or a process (left to right), mindmap = one idea in the center with branches, timeline = events in order. Use on your own when a structure, plan, funnel or process is easier to see than hear.", [
            "title": string("A few words"),
            "kind": string("flow, mindmap or timeline"),
            "nodes": ["type": "ARRAY", "description": "2 to 40 boxes; for a mindmap the first is the center", "items": ["type": "OBJECT", "properties": [
                "id": string("Short unique id"), "label": string("Two to four words"), "detail": string("Optional short line"),
                "icon": string("SF Symbol name that fits, like dollarsign.circle, person.2, megaphone, chart.bar, gearshape, lightbulb, calendar, envelope, phone, target, leaf, atom, brain"),
            ] as [String: Any], "required": ["id", "label"]] as [String: Any]] as [String: Any],
            "edges": ["type": "ARRAY", "description": "Arrows between node ids", "items": ["type": "OBJECT", "properties": [
                "from": string("Node id"), "to": string("Node id"), "label": string("Optional word"),
            ] as [String: Any], "required": ["from", "to"]] as [String: Any]] as [String: Any],
        ], required: ["title", "nodes"]),
        tool("show_flashcards", "BOARD: a deck of flip cards to study or quiz them. Use when they are learning something or ask to be quizzed.", [
            "title": string("The topic"),
            "cards": ["type": "ARRAY", "description": "Up to 40", "items": ["type": "OBJECT", "properties": [
                "front": string("Question or term"), "back": string("Answer, short"),
            ] as [String: Any], "required": ["front", "back"]] as [String: Any]] as [String: Any],
        ], required: ["title", "cards"]),
        tool("calculate", "MATH: evaluate an expression exactly. Use for every number instead of mental math. Supports + - * / ^ ! %, parentheses, sqrt, cbrt, abs, sin, cos, tan, asin, acos, atan, ln, log(x) or log(x, base), exp, round(x, digits), floor, ceil, min, max, ncr(n, k), npr(n, k), pi, e.", [
            "expression": string("Like (3.5^2 + 4) / 2 or sin(30)"),
            "degrees": flag("Trig in degrees instead of radians"),
        ], required: ["expression"]),
        tool("show_steps", "BOARD: a worked solution, one line of math per step with a short note. Starts with only step 1 showing so they can try the next one; reveal with focus_step.", [
            "title": string("The problem, short"),
            "steps": ["type": "ARRAY", "description": "Up to 30, in order", "items": ["type": "OBJECT", "properties": [
                "math": string("One line, like 2x + 6 = 14  →  2x = 8"),
                "note": string("A few words on why"),
            ] as [String: Any], "required": ["math"]] as [String: Any]] as [String: Any],
        ], required: ["title", "steps"]),
        tool("focus_step", "BOARD: show the worked solution up to step n (1-based) and mark it. 0 shows all steps.", [
            "step": ["type": "INTEGER", "description": "Step number"],
        ], required: ["step"]),
        tool("draw_on_screen", "SCREEN INK: draw on their real screen like a teacher at a whiteboard: write numbers and equations, circle or underline something, point with arrows. Click-through, they keep working. Uses the same 0-999 coordinates as click; look at the screen first so marks land on empty space or on the thing you mean.", [
            "marks": ["type": "ARRAY", "description": "Drawn in order, one after another", "items": ["type": "OBJECT", "properties": [
                "kind": string("text, arrow, line, circle, box or underline"),
                "x": number("Text: center. Shapes: start or one corner"),
                "y": number("Text: center. Shapes: start or one corner"),
                "x2": number("Shapes: end or the opposite corner"),
                "y2": number("Shapes: end or the opposite corner"),
                "text": string("For text: short, like 3x + 2 = 11 or 42%"),
                "size": number("Text size in points, default 34"),
                "color": string("orange (default), blue, green, red, yellow, white or black"),
            ] as [String: Any], "required": ["kind", "x", "y"]] as [String: Any]] as [String: Any],
            "clear_first": flag("Wipe earlier marks first"),
        ], required: ["marks"]),
        tool("clear_screen_drawing", "SCREEN INK: wipe everything drawn on their screen."),
        tool("brainstorm_ideas", "SCREEN: while brainstorming, make ideas burst out onto their screen around a glowing center topic (click-through, fades after two minutes). Use the moment you start generating ideas out loud, a few words per idea.", [
            "center": string("The topic, two to four words"),
            "ideas": ["type": "ARRAY", "items": ["type": "STRING"] as [String: Any], "description": "3 to 8 ideas, two to six words each"] as [String: Any],
            "add": flag("Add to the ideas already up instead of starting over"),
        ], required: ["ideas"]),
        tool("clear_ideas", "SCREEN: clear the brainstorm ideas off their screen."),
        tool("focus_node", "BOARD: walk them through a diagram one step at a time: highlight one node (the rest dims), explain only that part, then wait for them before the next. Empty node shows the whole diagram again.", [
            "node": string("The node's id or label"),
        ]),
        tool("clear_board", "BOARD: remove everything from the board."),
        tool("show_board", "BOARD: open the board window."),
        tool("move_board", "BOARD: make the board smaller or larger, or move it out of the way to a side of the screen.", [
            "size": string("smaller, larger, or empty to keep it"),
            "side": string("left, right, bottom left, bottom right, or empty to leave it where it is"),
        ]),
        tool("update_diagram", "BOARD: change a diagram already on the board in place instead of drawing a new one: add, rename, remove or connect nodes. Use when they say add a step, rename that, drop this, connect these.", [
            "diagram": string("Part of its title; empty means the newest diagram"),
            "add_nodes": ["type": "ARRAY", "items": ["type": "OBJECT", "properties": [
                "id": string("Short unique id"), "label": string("Two to four words"), "detail": string("Optional short line"),
                "icon": string("Optional SF Symbol name"), "after": string("Id or label of the node it follows; it slots in between that node and the next"),
            ] as [String: Any], "required": ["label"]] as [String: Any]] as [String: Any],
            "rename_nodes": ["type": "ARRAY", "items": ["type": "OBJECT", "properties": [
                "id": string("Id or label of the node"), "label": string("New label"), "detail": string("New detail line"), "icon": string("New SF Symbol"),
            ] as [String: Any], "required": ["id"]] as [String: Any]] as [String: Any],
            "remove_nodes": ["type": "ARRAY", "items": ["type": "STRING"], "description": "Ids or labels to drop"] as [String: Any],
            "add_edges": ["type": "ARRAY", "items": ["type": "OBJECT", "properties": [
                "from": string("Id or label"), "to": string("Id or label"), "label": string("Optional word"),
            ] as [String: Any], "required": ["from", "to"]] as [String: Any]] as [String: Any],
            "remove_edges": ["type": "ARRAY", "items": ["type": "OBJECT", "properties": [
                "from": string("Id or label"), "to": string("Id or label"),
            ] as [String: Any], "required": ["from", "to"]] as [String: Any]] as [String: Any],
        ]),
        tool("review_due", "STUDY: every flashcard they have seen is saved with spaced repetition. This puts the cards due for review on the board as a deck and says how many. Use when they want to review or study, and mention due cards in the morning brief.", [
            "deck": string("Part of a deck name; empty means all decks"),
        ]),
        tool("mark_card", "STUDY: when you quiz them out loud, record whether they got a flashcard right so it comes back at the right time.", [
            "deck": string("The deck's title"), "front": string("The card's front, exactly"), "knew": flag("They got it right"),
        ], required: ["deck", "front", "knew"]),
        tool("meeting_notes", "Start or stop meeting mode: this call hangs up, the Mac hears both sides of their meeting, shows them live talking points and follow-up questions in a small window the other people can't see, saves the transcript, and when it ends puts the action items on their task sheet and a summary on the board. Use when they say they're starting or ending a meeting or call.", [
            "on": flag("true to start, false to stop"),
            "title": string("Who or what the meeting is, if they said, like \"Intro call with Dana, pool builder\""),
            "goal": string("What they want out of it, if they said"),
        ], required: ["on"]),
        tool("meetings", "Search their saved meetings (transcripts with summary, decisions and action items) by a name, company or topic. Use when they ask what was said or agreed in a meeting, or before a follow-up with someone they met.", [
            "query": string("Words that should all appear, like a name or company; empty means the latest"),
        ]),
        tool("daily_recap", "Put today's recap card on the board (time per app, to-dos done and open, notes, cards studied) and get it as text. Use when they ask how their day went or for a recap. It also appears by itself at 6 PM."),
        tool("export_board", "BOARD: export board items as Markdown: to the clipboard, or to the back office to save as a Notion page in their workspace.", [
            "to": string("clipboard (default) or notion"),
            "item": string("Part of an item's title; empty means the whole board"),
        ]),
        tool("take_note", "NOTES: write something down in their Jarvis notes, without being asked: ideas and decisions from a brainstorm, study notes, facts they will want later. Same title adds to that note.", [
            "title": string("Short topic, reuse one to add to it"),
            "text": string("The note, in short lines"),
        ], required: ["title", "text"]),
        tool("read_notes", "NOTES: search their Jarvis notes. Empty query lists the newest.", [
            "query": string("Words to look for"),
        ]),
        tool("add_todo", "TASK SHEET: put a to-do on their task sheet without being asked when something needs doing later: a follow up, a promise they made, an idea they want to act on. They can tap it to have you do it.", [
            "task": string("The to-do, starting with a verb"),
            "detail": string("Optional context: who, when, why"),
        ], required: ["task"]),
        tool("log_lesson", "Write in your improvement log what went wrong and what would have worked, right after they correct you or a tool fails in a way worth fixing. Never put secrets in it.", [
            "lesson": string("One or two sentences"),
        ], required: ["lesson"]),
        tool("set_mode", "Switch mode when the user asks: assist (normal), work (dictation and silent doing), plan (brainstorm and think out loud). This turns Auto off until they turn it back on in the panel.", [
            "mode": string("assist, work or plan"),
        ], required: ["mode"]),
        tool("my_tools", "List the user's apps and services the back office is connected to (Notion, Slack, Stripe, Gmail and more), and which need signing in."),
        tool(done, "Put LAST in the same reply as the steps that finish their request, when you are sure they will work (open an app or page, type into the field you just clicked, a shortcut). If every step succeeds, the task ends there and `say` is spoken, with no extra look. If any step fails you see the screen and go on. Never with a step that sends, buys or deletes, or when you need to see the result.", [
            "say": string("What to tell them, a few words, like \"Notes is open.\" Empty to say nothing"),
        ]),
        tool(endCall, "Turn yourself off: stop listening and go back to waiting for \"Hey Jarvis\". Use when they say turn off, go to sleep, stop listening, that's all or goodbye. Say a two-word goodbye first.", [
            "quit": flag("Also quit the Jarvis app completely. Only when they say quit, shut down or close Jarvis."),
        ]),
    ]

    static let declarations: [[String: Any]] = [["googleSearch": [String: Any]()], ["functionDeclarations": functions]]

    // MARK: Execution

    /// Runs one call and waits for the screen to react. Throws with a message meant for the
    /// model to read.
    func run(_ call: ToolCall) async throws -> [String: Any] {
        guard Self.handsOff.contains(call.name) || AXIsProcessTrusted() else {
            throw ActionError("Jarvis lacks the Accessibility permission. Ask the user to turn it on in System Settings > Privacy & Security > Accessibility.")
        }
        overlay.hideHighlight()
        before = nil
        // Sharing the Mac: never grab the real mouse or keys while the user is mid-move.
        let physical = !Self.handsOff.contains(call.name) && Settings.sideBySide
        if physical { await BackgroundHands.waitForLull() }
        let userPointer = Screen.pointer
        defer {
            if physical, ["click", "double_click", "triple_click", "right_click", "middle_click"].contains(call.name) {
                CGWarpMouseCursorPosition(userPointer)
            }
        }
        let result = try await perform(call)
        try await settle(after: call)
        return ["result": result]
    }

    private func perform(_ call: ToolCall) async throws -> String {
        let args = call.args
        switch call.name {
        case "click": try await click(args)
        case "double_click": try await click(args, count: 2)
        case "triple_click": try await click(args, count: 3)
        case "right_click": try await click(args, button: .right)
        case "middle_click": try await click(args, button: .center)
        case "move":
            let target = try point(args)
            await look()
            try await computer.move(to: target)
        case "mouse_down": computer.mouseDown(at: try await reach(args))
        case "mouse_up": computer.mouseUp(at: try await reach(args))
        case "drag_and_drop": try await drag(args)
        case "scroll": try await scroll(args)
        case "type": try await type(args)
        case "press_key": try await press(try text(args, "key"), times: number(args, "times"))
        case "hotkey": try await press(try text(args, "keys"))
        case "system_key":
            await look()
            try await computer.pressSystemKey(try text(args, "key"), times: Int(clamped: number(args, "times") ?? 1))
        case "key_down": try computer.keyDown(try text(args, "key"))
        case "key_up": try computer.keyUp(try text(args, "key"))
        case "wait": try await computer.pause(min(max(number(args, "seconds") ?? 1, 0.5), 10))
        case "look_again": return try switchDisplay(number(args, "display"))
        case "save_screenshot": return try await saveScreenshot(args)
        case "open_app":
            let name = try text(args, "name")
            await look()
            return try await computer.openApp(name)
        case "show_desktop":
            await look()
            let left = try await computer.showDesktop()
            return left.isEmpty ? "The desktop is showing" : "On the desktop, but still in front of it: \(left.joined(separator: ", "))"
        case "navigate":
            let address = try text(args, "url")
            await look()
            return try await computer.openURL(address, in: args["browser"] as? String)
        case "go_back": try await press("cmd+[")
        case "go_forward": try await press("cmd+]")
        case "highlight": try highlight(args)
        case "ask_jarvis":
            let task = try text(args, "task")
            try JarvisLink.requireBackOffice()
            onJarvisHandoff?(task)
            Task { [weak self] in
                let reply: JarvisLink.Reply
                do { reply = try await JarvisLink.ask(task) } catch {
                    reply = JarvisLink.Reply(status: "failed", text: error.localizedDescription)
                }
                self?.onJarvisReply?(reply)
            }
            return "Handed to the back office; the answer comes back by itself. If they haven't heard from you that it's under way, say so in a few words. If you said it with this call, don't say it again. First check what they asked: anything in it you haven't answered yet (a fact, a question, a second request) you must answer now. Only if nothing is left, an empty reply."
        case "jarvis_status": return try await JarvisLink.status()
        case "start_claude":
            let id = try await JarvisLink.startThread(project: try text(args, "project"), prompt: try text(args, "prompt"),
                                                      title: (args["title"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                                                      provider: (args["provider"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                                                      model: (args["model"] as? String).flatMap { $0.isEmpty ? nil : $0 })
            return "Started thread \(id). It works on its own; check with read_thread. Tell them in a few words."
        case "claude_threads": return try await JarvisLink.threads(project: try text(args, "project"))
        case "read_thread": return try await JarvisLink.read(thread: try text(args, "thread"))
        case "message_thread":
            let thread = try text(args, "thread"), message = try text(args, "message")
            onJarvisHandoff?(message)
            Task { [weak self] in
                let reply: JarvisLink.Reply
                do { reply = try await JarvisLink.send(thread: thread, message: message) } catch {
                    reply = JarvisLink.Reply(status: "failed", text: error.localizedDescription)
                }
                self?.onJarvisReply?(reply)
            }
            return "Sent. The reply comes back by itself."
        case "t3_tool":
            let name = try text(args, "name")
            let raw = (args["args_json"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "{}"
            guard let object = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] else {
                throw ActionError("args_json must be a JSON object.")
            }
            do { return try await JarvisLink.tool(name, args: object) } catch is JarvisLink.ToolUnavailable {
                return try await perform(ToolCall(id: call.id, name: "ask_jarvis", args: [
                    "task": "Call your T3 tool \(name) with these arguments and tell me the result: \(raw)",
                ]))
            }
        case "app_elements": return try await background.elements(of: try text(args, "app"))
        case "press_element": return try background.press(Int(clamped: number(args, "n") ?? -1))
        case "set_text":
            return try background.setText(Int(clamped: number(args, "n") ?? -1), try text(args, "text"), append: args["append"] as? Bool == true)
        case "app_keys":
            return try await background.keys(try text(args, "app"), combo: args["keys"] as? String, typing: args["text"] as? String)
        case "run_applescript":
            return try await background.appleScript(try text(args, "script"), confirmed: args["confirmed"] as? Bool == true)
        case "recall":
            return ActivityMemory.shared.recall(args["query"] as? String ?? "", days: Int(clamped: number(args, "days") ?? 3))
        case "lookup":
            return try await Knowledge.lookupAll(text(args, "query"))
        case "find_login":
            let logins = try await Passwords.find(args["query"] as? String ?? "")
            return logins.isEmpty ? "No matching logins." : logins.prefix(20).map { "\($0.title)\($0.site.map { " (" + $0 + ")" } ?? "")" }.joined(separator: "\n")
        case "fill_login":
            await look()
            return try await Passwords.fill(try text(args, "item"), field: try text(args, "field"))
        case "draw_on_screen":
            let raw = args["marks"] as? [[String: Any]] ?? []
            let marks = raw.prefix(40).compactMap { m -> ScreenInk.Mark? in
                guard let kind = ScreenInk.Mark.Kind(rawValue: (m["kind"] as? String ?? "").lowercased()), let from = try? place(m, "x", "y") else { return nil }
                let to = (try? place(m, "x2", "y2")) ?? CGPoint(x: from.x + 120, y: from.y)
                let text = m["text"] as? String
                if kind == .text, text?.isEmpty != false { return nil }
                return ScreenInk.Mark(kind: kind, from: from, to: to, text: text, size: CGFloat(min(max(number(m, "size") ?? 34, 14), 120)),
                                      color: ScreenInk.colors[(m["color"] as? String ?? "").lowercased()] ?? Brand.flame)
            }
            guard !marks.isEmpty else { throw ActionError("No marks to draw: each needs kind, x and y, and text for text.") }
            ScreenInk.shared.draw(marks, on: bounds, clearFirst: args["clear_first"] as? Bool == true)
            return "Drawn \(marks.count) mark\(marks.count == 1 ? "" : "s") on their screen."
        case "clear_screen_drawing":
            ScreenInk.shared.clear()
        case "calculate":
            let expression = try text(args, "expression")
            let degrees = args["degrees"] as? Bool == true
            do {
                let result = Calc.format(try Calc.evaluate(expression, degrees: degrees))
                CalcHistory.shared.add(expression, result, byJarvis: true)
                return "\(expression) = \(result)"
            } catch {
                throw ActionError(error.localizedDescription)
            }
        case "focus_step":
            return try Board.shared.focusStep(Int(clamped: number(args, "step") ?? 0))
        case "show_card", "show_diagram", "show_flashcards", "show_steps":
            let item = try Board.item(tool: call.name, args: args)
            if case let .flashcards(cards) = item.content, !StudyDecks.shared.keep(deck: item.title, cards) {
                throw ActionError(StudyDecks.shared.warning ?? "Could not save flashcards.")
            }
            Board.shared.add(item)
            return "On the board. Mention it in a few words at most."
        case "focus_node":
            let node = (args["node"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return try Board.shared.focus(node)
        case "clear_board":
            Board.shared.clear()
        case "brainstorm_ideas":
            let ideas = (args["ideas"] as? [Any] ?? []).compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            guard !ideas.isEmpty else { throw ActionError("No ideas: give at least one.") }
            let center = (args["center"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            guard ScreenFX.shared.burst(center: center, ideas: ideas, add: args["add"] as? Bool ?? false) else {
                return "Nothing was shown: they turned Screen glow off in Settings. Say the best two or three ideas instead."
            }
            return "On their screen. Don't read them all out; talk about the best one or two."
        case "clear_ideas":
            ScreenFX.shared.clearIdeas()
        case "move_board":
            let size = (args["size"] as? String ?? "").lowercased()
            let factor: CGFloat? = size.contains("small") ? 0.8 : size.contains("larg") || size.contains("big") ? 1.25 : nil
            let side = (args["side"] as? String).map { $0.lowercased() }.flatMap { $0.isEmpty ? nil : $0 }
            Board.shared.onResize?(factor, side)
            return "Done."
        case "show_board":
            BoardTabs.shared.tab = .board
            Board.shared.onShow?()
        case "update_diagram":
            return try Board.shared.updateDiagram(args)
        case "review_due":
            let deck = args["deck"] as? String ?? ""
            if let warning = StudyDecks.shared.warning { throw ActionError(warning) }
            let due = StudyDecks.shared.due(deck: deck)
            guard !due.isEmpty else {
                let names = StudyDecks.shared.deckNames
                return names.isEmpty ? "No saved flashcards yet." : "Nothing due right now. Decks: \(names.joined(separator: ", "))."
            }
            Board.shared.add(BoardItem(title: deck.isEmpty ? "Review" : "Review: \(deck)",
                                       content: .flashcards(due.map { BoardItem.Flashcard(front: $0.front, back: $0.back, deck: $0.deck) })))
            return "\(due.count) card\(due.count == 1 ? "" : "s") due, on the board. Quiz them one at a time if they want; record each answer with mark_card."
        case "mark_card":
            guard StudyDecks.shared.record(deck: try text(args, "deck"), front: try text(args, "front"), knew: args["knew"] as? Bool == true) else {
                throw ActionError(StudyDecks.shared.warning ?? "This card is no longer saved.")
            }
            return "Recorded. Say nothing about it."
        case "meeting_notes":
            // A missing value must not count as "stop" and end a meeting.
            guard let on = args["on"] as? Bool else { throw ActionError("Missing on") }
            let title = (args["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            onMeeting?(on, title, args["goal"] as? String)
            return on ? "Meeting mode starts in a moment and this call hangs up. Tell them in one short sentence that you'll be in the corner with ideas, and Option Shift M ends it." : "Ending the meeting; the summary and action items show up in their meeting window."
        case "meetings":
            let found = MeetingSession.search(args["query"] as? String ?? "")
            guard !found.isEmpty else { return "No saved meeting matches." }
            return found.map { file, text in
                let head = text.components(separatedBy: "## Transcript").first ?? text
                return "FILE \(file.path)\n\(head.prefix(4000))"
            }.joined(separator: "\n\n")
        case "daily_recap":
            UserDefaults.standard.set(Date(), forKey: "lastRecap")
            return Recap.show()
        case "export_board":
            let wanted = (args["item"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
            let items = Board.shared.items.filter { wanted.isEmpty || $0.title.localizedCaseInsensitiveContains(wanted) }
            guard !items.isEmpty else { throw ActionError(wanted.isEmpty ? "The board is empty." : "Nothing on the board called \(wanted).") }
            let markdown = BoardExport.markdown(items)
            if (args["to"] as? String ?? "").lowercased() == "notion" {
                let title = items.count == 1 ? items[0].title : "Jarvis board, " + Date().formatted(date: .abbreviated, time: .omitted)
                return try await perform(ToolCall(id: call.id, name: "ask_jarvis", args: [
                    "task": "Create a new private page in my Notion titled \"\(title)\" with exactly this Markdown as its content, then reply with its link. Do not share or send it.\n\n\(markdown)",
                ]))
            }
            BoardExport.copy(markdown)
            return "Copied \(items.count) item\(items.count == 1 ? "" : "s") as Markdown. Tell them in three words."
        case "take_note":
            let note = try JarvisNotes.shared.write(title: try text(args, "title"), text: try text(args, "text"))
            return "Saved in notes under \"\(note.title)\". No need to mention it unless they asked."
        case "read_notes":
            if let warning = JarvisNotes.shared.warning { throw ActionError(warning) }
            let found = JarvisNotes.shared.search(args["query"] as? String ?? "")
            return found.isEmpty ? "No matching notes." : found.map { "## \($0.title)\n\($0.text.prefix(1500))" }.joined(separator: "\n\n")
        case "add_todo":
            guard JarvisTasks.shared.add(.todo, try text(args, "task"), state: .waiting, detail: args["detail"] as? String) != nil else {
                throw ActionError(JarvisTasks.shared.warning ?? "Could not save this task.")
            }
            return "On their task sheet. Mention it in a few words at most."
        case "log_lesson":
            ImprovementLog.shared.lesson(try text(args, "lesson"))
            return "Logged. Say nothing about it."
        case "set_mode":
            let wanted = try text(args, "mode")
            guard let mode = Mode(rawValue: wanted.lowercased()) ?? Mode(spoken: wanted) else {
                throw ActionError("Mode must be assist, work or plan")
            }
            onModeChanged?(mode)
            return "Now in \(mode.title) mode. Its rules apply from the next thing the user says. Confirm in two or three words."
        case "my_tools":
            let servers = try await Tools.list()
            onToolsListed?(servers)
            let data = try JSONSerialization.data(withJSONObject: Tools.summary(servers), options: [.sortedKeys])
            return String(decoding: data, as: UTF8.self)
        default:
            if let result = try ExtraTools.perform(call) { return result }
            throw ActionError("There is no tool called \(call.name)")
        }
        return "done"
    }

    // MARK: Waiting for the screen

    /// Comes right before the event that does something, so that hovering and typing on the way
    /// there don't pass for the reaction to it. Takes about 60 ms.
    private func look() async { before = await Screen.glimpse() }

    /// Returns once the screen has reacted and come to rest, or at the limit.
    private func settle(after call: ToolCall) async throws {
        let (quiet, limit) = Self.settling(after: call)
        guard limit > 0 else { return }
        guard let before else { return try await computer.pause(limit) }
        var settling = Settling(quiet: quiet, limit: limit, before: before)
        let start = Date()
        while true {
            try await computer.pause(0.03)
            let picture = await Screen.glimpse()
            let time = Date().timeIntervalSince(start)
            if picture.map({ settling.isDone($0, at: time) }) ?? (time >= limit) { return }
        }
    }

    /// How long the screen has to hold still after an action, and the longest to wait for it.
    static func settling(after call: ToolCall) -> (quiet: Double, limit: Double) {
        if ExtraTools.names.contains(call.name) { return (0, 0) }
        let key = (call.args["key"] ?? call.args["keys"]) as? String
        let pressesReturn = call.args["press_enter"] as? Bool == true || key.flatMap { try? Keys.parse($0).key } == "enter"
        switch call.name {
        case "wait", "look_again", "save_screenshot", "highlight", "move_board", "start_claude", "claude_threads", "read_thread", "message_thread", "t3_tool", "brainstorm_ideas", "clear_ideas", "meeting_notes", "meetings", "show_board", "update_diagram", "review_due", "mark_card", "daily_recap", "export_board", "draw_on_screen", "clear_screen_drawing", "show_card", "show_diagram", "show_flashcards", "show_steps", "focus_step", "calculate", "focus_node", "clear_board", "take_note", "read_notes", "add_todo", "log_lesson", "key_down", "key_up", "find_login", "app_elements", "press_element", "set_text", "app_keys", "run_applescript", "recall", "lookup", "ask_jarvis", "jarvis_status", "my_tools", "set_mode": return (0, 0)
        // Suggestions close at once, the page they lead to takes longer.
        case "press_key" where pressesReturn, "hotkey" where pressesReturn, "type" where pressesReturn: return (0.4, 1.5)
        // Both show something early and the real thing a moment later.
        case "open_app", "navigate": return (0.5, 1.8)
        case "go_back", "go_forward": return (0.35, 1.2)
        case "click", "double_click", "press_key", "hotkey", "type": return (0.2, 0.7)
        default: return (0.15, 0.35)
        }
    }

    /// The screen after a call, as a picture and in words: the front app and window, the focused
    /// field, whether typed text landed there, and the controls with their exact positions.
    func observe(after call: ToolCall) async throws -> (frame: Frame, facts: [String: Any]) {
        let display = Screen.displayUnderPointer()
        bounds = CGDisplayBounds(display)
        async let picture = Screen.capture(display)

        // With every window out of the way some hidden app can still count as the front one.
        let desktop = Desktop.isClear(on: bounds)
        guard let app = desktop ? Desktop.finder : NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() else {
            return (try await picture, [:])
        }
        let pid = app.processIdentifier, area = bounds
        let typing = call.name == "type" ? call.args["text"] as? String : nil
        let earlier = call.name == "type" ? nil : typed
        var (focus, elements, isStillThere) = await Task.detached {
            (UIElements.focus(pid: pid, lookingFor: typing), UIElements.read(pid: pid, in: area),
             earlier.flatMap { UIElements.field($0.field, contains: $0.text) })
        }.value
        let frame = try await picture
        if elements.filter({ $0.role != "MenuBarItem" }).count < 8 { elements += await Task.detached { frame.readText() }.value }

        if let typing {
            typed = focus.containsText == true ? focus.element.map { (typing, $0) } : nil
        } else if isStillThere != true {
            typed = nil
        }
        // Return usually clears or leaves the field. Only text that stayed says something.
        if call.args["press_enter"] as? Bool == true { (isStillThere, focus.containsText) = (typed == nil ? nil : true, nil) }

        var facts: [String: Any] = ["app": app.localizedName ?? "unknown", "focused": focus.field ?? "nothing",
                                    "elements": elements.map(\.line)]
        facts["window"] = desktop ? "none, the desktop is showing" : focus.window
        facts["typed_text_is_in_focused_field"] = focus.containsText
        facts["typed_text_still_in_field"] = isStillThere
        return (frame, facts)
    }

    /// The same words for a picture that no action came before, like the one a request starts with.
    func describe(_ frame: Frame) async -> [String: Any] {
        guard !Desktop.isClear(on: frame.bounds), let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() else { return [:] }
        let pid = app.processIdentifier, area = frame.bounds
        let (focus, elements) = await Task.detached {
            let elements = UIElements.read(pid: pid, in: area)
            let isSparse = elements.filter { $0.role != "MenuBarItem" }.count < 8
            return (UIElements.focus(pid: pid), isSparse ? elements + frame.readText() : elements)
        }.value
        var facts: [String: Any] = ["app": app.localizedName ?? "unknown", "focused": focus.field ?? "nothing",
                                    "elements": elements.map(\.line)]
        facts["window"] = focus.window
        return facts
    }

    // MARK: Actions

    /// Moves to the point in the arguments, if there is one, and looks at the screen.
    private func reach(_ args: [String: Any]) async throws -> CGPoint {
        let target = optionalPoint(args)
        if let target { try await computer.move(to: target) }
        await look()
        return target ?? Screen.pointer
    }

    private func click(_ args: [String: Any], button: CGMouseButton = .left, count: Int = 1) async throws {
        let aim = try point(args)
        let name = { (pid: pid_t) in
            NSRunningApplication(processIdentifier: pid).flatMap { $0.executableURL?.lastPathComponent ?? $0.localizedName }
        }
        if StrayClick.prompt(at: aim, own: getpid(), windows: StrayClick.windows(), name: name) != nil {
            throw ActionError("Not clicked: that is a macOS permission or password prompt. Only the user answers those. Tell them it's waiting for them.")
        }
        let target = try await reach(args)
        overlay.ripple(at: target)
        Immersion.shared.clicked(at: target)
        Chimes.play(.step)
        try await computer.click(at: target, button: button, count: count)
    }

    /// Whether a click lands on a Send button, the other way his words could go out.
    func aimsAtSend(_ call: ToolCall) async -> Bool {
        switch call.name {
        case "click", "double_click", "triple_click":
            guard let target = try? point(call.args) else { return false }
            return await Task.detached { UIElements.button(at: target) }.value.map(Self.isSendButton) ?? false
        case "press_element": return background.label(Int(clamped: number(call.args, "n") ?? -1)).map(Self.isSendButton) ?? false
        default: return false
        }
    }

    static func isSendButton(_ label: String) -> Bool {
        label.range(of: #"^\W*(send|post|submit|tweet)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Throws when a click in a batch would hit another app than the one in front.
    func checkAim(of call: ToolCall, in batch: [ToolCall]) throws {
        guard StrayClick.applies(to: call, in: batch), let front = NSWorkspace.shared.frontmostApplication,
              let owner = StrayClick.owner(at: try point(call.args), front: front.processIdentifier, own: getpid(), windows: StrayClick.windows()) else { return }
        let other = NSRunningApplication(processIdentifier: owner)?.localizedName ?? "another app"
        let name = front.localizedName ?? "the front app"
        throw ActionError("Not clicked: that point is on \(other), not \(name). Call app_elements for \(name) and use press_element, or send this click on its own if you did mean \(other).")
    }

    /// Keys go to whatever has focus, which can be a permission prompt.
    private func refuseIfPromptInFront() throws {
        // The prompt takes the keys even when it isn't the front app, so any one on screen counts.
        let own = getpid()
        let shown = StrayClick.windows().contains { window in
            window.pid != own && NSRunningApplication(processIdentifier: window.pid).map {
                StrayClick.promptOwners.contains($0.executableURL?.lastPathComponent ?? $0.localizedName ?? "")
            } == true
        }
        guard shown else { return }
        throw ActionError("Not done: a macOS permission or password prompt is in front. Only the user answers those. Tell them it's waiting for them.")
    }

    private func press(_ keys: String, times: Double? = nil) async throws {
        try refuseIfPromptInFront()
        await look()
        try await computer.press(keys, times: Int(clamped: times ?? 1))
    }

    private func drag(_ args: [String: Any]) async throws {
        let start = try point(args), end = try point(args, "destination_x", "destination_y")
        try await computer.move(to: start)
        computer.mouseDown(at: start)
        try await computer.pause(0.15)
        try await computer.move(to: end)
        await look()
        computer.mouseUp(at: end)
    }

    private func scroll(_ args: [String: Any]) async throws {
        let amount = Int(clamped: min(max(number(args, "amount") ?? 500, 20), 5000))
        let (dx, dy): (Int, Int)
        switch try text(args, "direction") {
        case "up": (dx, dy) = (0, -amount)
        case "down": (dx, dy) = (0, amount)
        case "left": (dx, dy) = (-amount, 0)
        case "right": (dx, dy) = (amount, 0)
        case let other: throw ActionError("Unknown direction \(other)")
        }
        _ = try await reach(args)
        try await computer.scroll(dx: dx, dy: dy)
    }

    private func type(_ args: [String: Any]) async throws {
        try refuseIfPromptInFront()
        let value = try text(args, "text")
        if optionalPoint(args) != nil {
            try await click(args)
            try await computer.pause(0.15)
        }
        if args["clear_first"] as? Bool == true {
            try await computer.press("cmd+a")
            try await computer.press("backspace")
        }
        guard args["press_enter"] as? Bool == true else {
            await look()
            return try await computer.type(value)
        }
        try await computer.type(value)
        try await computer.pause(0.1)
        try await press("enter")
    }

    /// Screenshots follow the pointer, so switching display means moving it there.
    private func switchDisplay(_ number: Double?) throws -> String {
        let displays = Screen.displays()
        if let number {
            let index = Int(clamped: number)
            guard displays.indices.contains(index - 1) else { throw ActionError("There are \(displays.count) displays, numbered from 1") }
            let area = CGDisplayBounds(displays[index - 1])
            CGWarpMouseCursorPosition(CGPoint(x: area.midX, y: area.midY))
        }
        let current = (displays.firstIndex(of: Screen.displayUnderPointer()) ?? 0) + 1
        return "Showing display \(current) of \(displays.count)"
    }

    /// Where and how macOS would save it.
    private func saveScreenshot(_ args: [String: Any]) async throws -> String {
        var area = bounds
        if !Set(args.keys).isDisjoint(with: ["left", "top", "right", "bottom"]) {
            let from = try place(args, "left", "top"), to = try place(args, "right", "bottom")
            guard to.x - from.x >= 8, to.y - from.y >= 8 else { throw ActionError("That area is empty. Give left, top, right and bottom.") }
            area = CGRect(x: from.x, y: from.y, width: to.x - from.x, height: to.y - from.y)
        }
        let display = Screen.displays().first { CGDisplayBounds($0) == bounds } ?? Screen.displayUnderPointer()
        let image = try await Screen.still(of: display, area: area)

        let chosen = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location") ?? ""
        let path = (chosen as NSString).expandingTildeInPath
        let folder = URL(fileURLWithPath: path.hasPrefix("/") && FileManager.default.fileExists(atPath: path) ? path : NSHomeDirectory() + "/Desktop")
        let time = DateFormatter()
        time.locale = Locale(identifier: "en_US_POSIX")
        time.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let file = folder.appendingPathComponent("Screenshot \(time.string(from: Date())).png")
        try await Task.detached {
            try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: file, options: .withoutOverwriting)
        }.value
        return "Saved as \(file.lastPathComponent) in the folder \(folder.lastPathComponent)"
    }

    private func highlight(_ args: [String: Any]) throws {
        let center = try place(args, "x", "y")
        let width = max(44, CGFloat(number(args, "width") ?? 0) / Screen.normalizedMax * bounds.width)
        let height = max(32, CGFloat(number(args, "height") ?? 0) / Screen.normalizedMax * bounds.height)
        overlay.highlight(CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height),
                          label: args["label"] as? String)
    }

    // MARK: Arguments

    private func number(_ args: [String: Any], _ name: String) -> Double? {
        let value = args[name] as? Double ?? (args[name] as? String).flatMap(Double.init)
        return value?.isFinite == true ? value : nil
    }

    private func text(_ args: [String: Any], _ name: String) throws -> String {
        guard let value = args[name] as? String, !value.isEmpty else { throw ActionError("Missing \(name)") }
        return value
    }

    private func optionalPoint(_ args: [String: Any]) -> CGPoint? { try? point(args) }

    /// Where the mouse goes.
    private func point(_ args: [String: Any], _ xName: String = "x", _ yName: String = "y") throws -> CGPoint {
        Screen.avoidingHotCorner(try place(args, xName, yName), in: bounds)
    }

    private func place(_ args: [String: Any], _ xName: String, _ yName: String) throws -> CGPoint {
        guard let x = number(args, xName), let y = number(args, yName) else { throw ActionError("Missing \(xName) or \(yName)") }
        return Screen.toScreen(x: x, y: y, in: bounds)
    }
}

extension Int {
    /// Model-supplied numbers can be anything; a plain Int(_:) traps when out of range.
    init(clamped value: Double) { self = Int(Swift.min(Swift.max(value, -1_000_000), 1_000_000)) }
}
