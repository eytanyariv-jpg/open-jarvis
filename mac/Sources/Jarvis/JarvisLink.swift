import AppKit
import Foundation
@preconcurrency import UserNotifications

/// The bridge to Jarvis's back office. Two kinds, picked by JARVIS_BACKOFFICE in jarvis.env:
/// - "claude" (simplest): each job runs `claude -p` (Claude Code) in the home folder
///   (JARVIS_HOME, default ~/jarvis-home), which holds AGENTS.md, the brain and the skills.
/// - "t3" (default when unset): the Jarvis home thread on a T3 Code server on this Mac, driven
///   with its `t3 thread` command. Adds projects, threads you can open, and scheduled tasks.
/// Slow or big jobs (email, pipeline, routines, code, research) go there. Screen work stays here.
enum JarvisLink {
    struct Reply: Sendable {
        let status: String
        let text: String
    }

    /// Longest a back-office job may run before this app stops waiting for it. The job itself
    /// keeps going on the server, and jarvis_status can still read it.
    static let patience: TimeInterval = 30 * 60

    static var usesClaudeCode: Bool { Settings.config("JARVIS_BACKOFFICE")?.lowercased() == "claude" }
    static var homeFolder: String { expand(Settings.config("JARVIS_HOME") ?? "~/jarvis-home") }

    static var isConnected: Bool { usesClaudeCode || Settings.jarvisHomeThread != nil }

    static func requireBackOffice() throws {
        if usesClaudeCode { return }
        _ = try requireHome()
    }

    static func requireHome() throws -> String {
        guard let thread = Settings.jarvisHomeThread else {
            throw ActionError("Jarvis's home thread isn't set. Ask the user to add it in the menu bar panel under Back office.")
        }
        return thread
    }

    /// Sends a task to the home thread and waits for its answer.
    static func ask(_ task: String) async throws -> Reply {
        if usesClaudeCode { return try await ClaudeOffice.shared.ask(task) }
        let thread = try requireHome()
        let output = try await t3(["thread", "send", "--wait", "--json", thread, "-"], input: task, timeout: patience)
        return try reply(fromSendOutput: output)
    }

    /// The home thread's state and the start of its latest answer.
    static func status() async throws -> String {
        if usesClaudeCode { return await ClaudeOffice.shared.status() }
        let thread = try requireHome()
        let output = try await t3(["thread", "show", "--json", "--messages", "2", thread], input: nil, timeout: 60)
        return try summary(fromShowOutput: output)
    }

    // MARK: Driving T3 Code

    /// Starts a new coding-agent thread in a project (an id or a folder on this Mac) and returns
    /// its id at once; the agent keeps working on the server.
    static func startThread(project: String, prompt: String, title: String?, provider: String?, model: String?) async throws -> String {
        var args = ["thread", "start", "--json"]
        if let title { args += ["--title", title] } else { args.append("--generate-title") }
        if let provider, let model { args += ["--provider", provider, "--model", model] }
        args += [expand(project), "-"]
        let output = try await t3(args, input: prompt, timeout: 120)
        guard let object = lastJSONObject(in: output, whole: true), let id = object["threadId"] as? String else {
            throw ActionError("T3 didn't start the thread: \(output.suffix(300))")
        }
        return id
    }

    /// A project's threads, newest first, one line each.
    static func threads(project: String) async throws -> String {
        let output = try await t3(["thread", "list", "--json", "--project", expand(project)], input: nil, timeout: 60)
        guard let data = output[(output.firstIndex(of: "[") ?? output.startIndex)...].data(using: .utf8),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw ActionError("Couldn't read the threads: \(output.suffix(300))")
        }
        if list.isEmpty { return "No threads in that project yet." }
        return list.prefix(15).map { thread in
            let status = thread["waitingForInput"] as? Bool == true ? "needs input" : thread["status"] as? String ?? "?"
            return "\(thread["threadId"] as? String ?? "?")  \(status)  \(thread["title"] as? String ?? "")"
        }.joined(separator: "\n")
    }

    static func read(thread: String) async throws -> String {
        let output = try await t3(["thread", "show", "--json", "--messages", "3", thread], input: nil, timeout: 60)
        return try summary(fromShowOutput: output)
    }

    /// Sends a message to any thread (or answers its question) and waits for the reply.
    static func send(thread: String, message: String) async throws -> Reply {
        let output = try await t3(["thread", "send", "--wait", "--json", thread, "-"], input: message, timeout: patience)
        return try reply(fromSendOutput: output)
    }

    /// Calls any of the T3 server's own tools (projects, schedules, workflows, MCP servers).
    /// Needs a t3 with `thread tool`; an older one says so and the caller hands the job over.
    static func tool(_ name: String, args: [String: Any]) async throws -> String {
        let json = String(data: try JSONSerialization.data(withJSONObject: args), encoding: .utf8) ?? "{}"
        do {
            return String(try await t3(["thread", "tool", name, "-"], input: json, timeout: 120).suffix(4000))
        } catch let error as ActionError {
            let text = error.localizedDescription.lowercased()
            if ["unknown subcommand", "unrecognized", "expected one of", "invalid subcommand"].contains(where: text.contains) { throw ToolUnavailable() }
            throw error
        }
    }

    struct ToolUnavailable: Error {}

    static func expand(_ project: String) -> String {
        project.hasPrefix("~") ? (project as NSString).expandingTildeInPath : project
    }

    // MARK: Parsing

    /// `send --wait --json` prints {threadId, status, reply, error} on its last line.
    static func reply(fromSendOutput output: String) throws -> Reply {
        guard let object = lastJSONObject(in: output) else {
            throw ActionError("Jarvis's back office didn't answer: \(output.suffix(300))")
        }
        let status = object["status"] as? String ?? "unknown"
        let text = (object["reply"] as? String) ?? (object["error"] as? String) ?? ""
        return Reply(status: status, text: text.isEmpty ? "(no reply text)" : text)
    }

    /// `show --json` prints {thread: {status, title, ...}, messages: [{role, text}], error}.
    static func summary(fromShowOutput output: String) throws -> String {
        guard let object = lastJSONObject(in: output, whole: true) else {
            throw ActionError("Couldn't read Jarvis's home thread: \(output.suffix(300))")
        }
        let thread = object["thread"] as? [String: Any] ?? [:]
        let status = thread["status"] as? String ?? "unknown"
        let latest = (object["messages"] as? [[String: Any]] ?? []).last { $0["role"] as? String == "assistant" }
        var lines = ["status: \(status)"]
        if let waiting = thread["pendingRequestCount"] as? Int, waiting > 0 { lines.append("waiting for \(waiting) answer(s) from the user") }
        if let error = object["error"] as? String { lines.append("error: \(error)") }
        if let text = latest?["text"] as? String { lines.append("latest answer: \(text.prefix(1500))") }
        return lines.joined(separator: "\n")
    }

    /// The CLI may log before its JSON, so read from the end.
    static func lastJSONObject(in output: String, whole: Bool = false) -> [String: Any]? {
        var candidates = output.split(separator: "\n").reversed().map(String.init)
        // Pretty-printed JSON spans lines: try everything from the first brace too.
        if whole, let brace = output.firstIndex(of: "{") { candidates.insert(String(output[brace...]), at: 0) }
        for candidate in candidates {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            return object
        }
        return nil
    }

    // MARK: Running t3

    /// Runs `t3` through a login shell, so a GUI app finds it on the same PATH as the
    /// user's terminal. Arguments go in as "$@", never pasted into the command line.
    static func t3(_ args: [String], input: String?, timeout: TimeInterval) async throws -> String {
        try await run("t3", args, input: input, timeout: timeout)
    }

    static func run(_ command: String, _ args: [String], input: String?, timeout: TimeInterval, in folder: String? = nil) async throws -> String {
        try await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-lc", Tools.path + command + " \"$@\"", command] + args
            if let folder { process.currentDirectoryURL = URL(fileURLWithPath: folder) }
            let output = Pipe(), feed = Pipe()
            process.standardOutput = output
            process.standardError = output
            process.standardInput = feed
            do { try process.run() } catch { throw ActionError("Couldn't start \(command): \(error.localizedDescription)") }
            // On its own, so a job that answers before it has read everything can't leave both sides waiting.
            DispatchQueue.global().async { write(input ?? "", to: feed) }
            let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            timer.cancel()
            let text = String(decoding: data, as: UTF8.self)
            // 2: the thread stopped to ask the user something. Its JSON says what.
            guard [0, 2].contains(process.terminationStatus) else {
                if process.terminationStatus == 127 { throw ActionError("The \(command) command isn't installed on this Mac.") }
                throw ActionError("\(command) failed (\(process.terminationStatus)): \(text.suffix(300))")
            }
            return text
        }.value
    }

    /// Writes a command's input and closes it. A command that quits without reading it (not
    /// installed, bad arguments) must not take the app down with a broken pipe signal.
    static func write(_ text: String, to pipe: Pipe) {
        let handle = pipe.fileHandleForWriting
        _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
        try? handle.write(contentsOf: Data(text.utf8))
        try? handle.close()
    }

    // MARK: When no call is up

    /// A banner, for an answer that comes back after the call ended.
    @MainActor static func notify(_ reply: Reply) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = reply.status == "completed" ? "Jarvis finished" : "Jarvis: \(reply.status)"
            content.body = String(reply.text.prefix(240))
            content.sound = .default
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    /// Asks for the home thread id; the user copies it from the Jarvis app or `t3 thread list`.
    @MainActor static func askForHomeThread() {
        let alert = NSAlert()
        alert.messageText = "Jarvis home thread"
        alert.informativeText = "Paste the id of the Jarvis home thread on this Mac's Jarvis server. Big jobs you hand off by voice go there."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.stringValue = Settings.jarvisHomeThread ?? ""
        field.placeholderString = "Thread id"
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Settings.jarvisHomeThread = field.stringValue
    }
}

/// The Claude Code back office: one `claude -p` run per job in the home folder. Jobs don't share a
/// conversation; what should last goes in the home's brain and memory files, which every run reads.
actor ClaudeOffice {
    static let shared = ClaudeOffice()

    private struct Job { let task: String; var status: String; var text: String; let started: Date }
    private var jobs: [Job] = []

    func ask(_ task: String) async throws -> JarvisLink.Reply {
        let index = jobs.count
        jobs.append(Job(task: task, status: "running", text: "", started: Date()))
        let folder = JarvisLink.homeFolder
        guard FileManager.default.fileExists(atPath: folder) else {
            jobs[index].status = "failed"
            throw ActionError("The back office folder \(folder) is missing. Run setup.sh, or set JARVIS_HOME in jarvis.env.")
        }
        var args = ["-p", "--output-format", "json"]
        if let model = Settings.config("JARVIS_BACKOFFICE_MODEL") { args += ["--model", model] }
        do {
            let output = try await JarvisLink.run("claude", args, input: task, timeout: JarvisLink.patience, in: folder)
            let reply = try Self.reply(fromPrintOutput: output)
            jobs[index].status = reply.status
            jobs[index].text = reply.text
            return reply
        } catch {
            jobs[index].status = "failed"
            jobs[index].text = error.localizedDescription
            throw error
        }
    }

    func status() -> String {
        guard !jobs.isEmpty else { return "status: idle\nNo back office jobs since Jarvis started." }
        return jobs.suffix(3).reversed().map { job in
            let minutes = Int(Date().timeIntervalSince(job.started) / 60)
            var line = "\(job.status) (\(minutes) min ago): \(job.task.prefix(120))"
            if !job.text.isEmpty { line += "\nlatest answer: \(job.text.prefix(1200))" }
            return line
        }.joined(separator: "\n\n")
    }

    /// `claude -p --output-format json` prints {"type":"result","is_error":false,"result":"..."}.
    static func reply(fromPrintOutput output: String) throws -> JarvisLink.Reply {
        guard let object = JarvisLink.lastJSONObject(in: output, whole: true) else {
            throw ActionError("Claude Code didn't answer: \(output.suffix(300))")
        }
        let failed = object["is_error"] as? Bool == true
        let text = (object["result"] as? String) ?? (object["error"] as? String) ?? ""
        return JarvisLink.Reply(status: failed ? "failed" : "completed", text: text.isEmpty ? "(no reply text)" : text)
    }
}
