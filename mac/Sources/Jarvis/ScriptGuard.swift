import Foundation

/// Reads AppleScript well enough to see what it would do before it runs. Comments, line
/// continuations and extra spaces are taken out first, so "do  (* *)  shell ¬ script" is still
/// recognized. This catches known ways out of an app. It is not a sandbox: see SECURITY.md.
enum ScriptGuard {
    /// The script without comments and with single spaces. `code` also has its strings emptied,
    /// so a note that mentions a command isn't mistaken for one.
    static func read(_ source: String) -> (full: String, code: String) {
        let text = Array(source)
        var full = "", code = "", string = ""
        var i = 0
        func next(_ c: Character) -> Bool { i + 1 < text.count && text[i + 1] == c }
        while i < text.count {
            let c = text[i]
            if c == "\"" {
                string = ""
                i += 1
                while i < text.count, text[i] != "\"" {
                    if text[i] == "\\", i + 1 < text.count { i += 1 }
                    string.append(text[i])
                    i += 1
                }
                i += 1
                full += "\"" + string + "\""
                code += "\"\""
            } else if c == "(", next("*") {
                // These nest.
                var depth = 0
                repeat {
                    if text[i] == "(", next("*") { depth += 1; i += 2 }
                    else if text[i] == "*", next(")") { depth -= 1; i += 2 }
                    else { i += 1 }
                } while depth > 0 && i < text.count
                full += " "
                code += " "
            } else if c == "#" || (c == "-" && next("-")) {
                while i < text.count, !text[i].isNewline { i += 1 }
            } else {
                let kept: Character = c == "¬" || c.isWhitespace ? " " : c
                full.append(kept)
                code.append(kept)
                i += 1
            }
        }
        return (squeeze(full), squeeze(code))
    }

    /// Apps that can run commands or change what Jarvis is allowed to do.
    private static let offLimits = ["terminal", "iterm", "warp", "ghostty", "kitty", "alacritty", "script editor", "scripteditor",
                                    "system preferences", "systempreferences", "system settings", "systemsettings", "keychain"]
    private static let commands = ["do shell script", "do script", "run script", "load script", "use framework", "keystroke", "key code", "administrator privileges"]

    /// What in the script is never allowed, or nil.
    static func forbidden(_ source: String) -> String? {
        let (full, code) = read(source)
        // As written too, in case the reading above is fooled about where a string ends.
        let plain = squeeze(source)
        if let hit = commands.first(where: { code.contains($0) }) { return hit }
        if let hit = ["do shell script", "keystroke", "key code", "administrator privileges"].first(where: plain.contains) { return hit }
        // «event sysoexec» is "do shell script" by its raw code. Scripts have no need for those.
        if code.contains("«") || code.contains("<<") { return "raw event codes" }
        for name in apps(in: full) + apps(in: plain) {
            if let hit = offLimits.first(where: name.contains) { return hit }
        }
        return ["system preferences", "system settings", "keychain"].first(where: plain.contains)
    }

    /// Names, bundle ids and paths of the apps a script mentions.
    private static func apps(in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"\bapp(?:lication)?\s*(?:id\s*|file\s*)?\(*\s*"([^"]*)""#) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range(at: 1), in: text).map { String(text[$0]) }
        }
    }

    private static func squeeze(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "¬", with: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
