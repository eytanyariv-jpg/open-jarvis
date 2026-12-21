import Foundation

/// The user's tools (Notion, Slack, Stripe and the rest) as Jarvis's back office
/// sees them: the MCP servers Claude Code has in the Jarvis home folder, from `claude mcp list`.
/// The panel shows them, and the voice brain can name them and hand work to the back office.
enum Tools {
    struct Server: Equatable, Sendable, Identifiable {
        enum State: String, Sendable { case connected, needsAuth, failed, unknown }
        let name: String
        let state: State
        var id: String { name }

        /// "claude.ai Notion" reads as "Notion".
        var title: String {
            let bare = name.hasPrefix("claude.ai ") ? String(name.dropFirst(10)) : name
            return bare.prefix(1).uppercased() + bare.dropFirst()
        }
    }

    /// Where the back office runs. Claude Code reads that folder's .mcp.json on top of the
    /// user's own servers and claude.ai connectors.
    static var homeFolder: String {
        Settings.config("JARVIS_HOME_DIR") ?? JarvisLink.homeFolder
    }

    static func list() async throws -> [Server] {
        let output = try await run("cd \"$1\" 2>/dev/null || cd ~; claude mcp list", args: [homeFolder], timeout: 120)
        return parse(output)
    }

    /// Lines look like `name: command or url - ✓ Connected`. Names can hold spaces and colons
    /// come again in URLs, so the name ends at the first ": " and the state is after the last " - ".
    static func parse(_ output: String) -> [Server] {
        output.split(whereSeparator: \.isNewline).compactMap { raw -> Server? in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let colon = line.range(of: ": "), let dash = line.range(of: " - ", options: .backwards),
                  colon.upperBound <= dash.lowerBound else { return nil }
            let name = String(line[..<colon.lowerBound]).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !name.contains("Checking") else { return nil }
            let status = line[dash.upperBound...].lowercased()
            let state: Server.State
            if status.contains("✓") || status.contains("connected") && !status.contains("fail") { state = .connected }
            else if status.contains("auth") { state = .needsAuth }
            else if status.contains("✗") || status.contains("fail") { state = .failed }
            else { state = .unknown }
            return Server(name: name, state: state)
        }
        .sorted { ($0.state == .connected ? 0 : 1, $0.title.lowercased()) < ($1.state == .connected ? 0 : 1, $1.title.lowercased()) }
    }

    /// For the voice brain: what the back office can reach right now.
    static func summary(_ servers: [Server]) -> [String: Any] {
        [
            "connected": servers.filter { $0.state == .connected }.map(\.title),
            "needs_sign_in": servers.filter { $0.state == .needsAuth }.map(\.title),
            "not_working": servers.filter { $0.state == .failed }.map(\.title),
            "how_to_use": "These tools belong to the back office. Use ask_jarvis to read or do anything with them.",
        ]
    }

    /// ~/.local/bin is often only added in .zshrc, which a login shell skips.
    static let path = "export PATH=\"$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH\"; "

    /// A login shell, so the app finds `claude` on the same PATH as the user's terminal.
    static func run(_ script: String, args: [String], timeout: TimeInterval) async throws -> String {
        try await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-lc", path + script, "jarvis"] + args
            let output = Pipe()
            process.standardOutput = output
            process.standardError = output
            process.standardInput = FileHandle.nullDevice
            do { try process.run() } catch { throw ActionError("Couldn't start claude: \(error.localizedDescription)") }
            let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            timer.cancel()
            let text = String(decoding: data, as: UTF8.self)
            if process.terminationStatus == 127 { throw ActionError("Claude Code isn't installed on this Mac.") }
            return text
        }.value
    }
}
