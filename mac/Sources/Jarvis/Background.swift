import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Jarvis's second pair of hands: it works in an app through Accessibility, keys sent to that
/// app alone and AppleScript, without the real mouse, the keyboard focus or the front window.
/// So the user keeps working while Jarvis does its job next to them.
@MainActor
final class BackgroundHands {
    struct Item {
        let element: AXUIElement
        let role: String
        let label: String
    }

    private var items: [Item] = []
    private var itemsApp: pid_t = 0
    nonisolated private static let maxItems = 150
    nonisolated private static let actionable: Set<String> = [
        "AXButton", "AXLink", "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXCheckBox",
        "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXMenuItem", "AXTab", "AXRow", "AXCell", "AXStaticText",
    ]

    // MARK: Apps

    /// A running app by name, or the app opened in the background if it isn't running.
    func app(_ name: String) async throws -> NSRunningApplication {
        func plain(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        let wanted = plain(name)
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        if let app = running.first(where: { plain($0.localizedName ?? "") == wanted })
            ?? running.filter({ plain($0.localizedName ?? "").contains(wanted) }).min(by: { ($0.localizedName ?? "").count < ($1.localizedName ?? "").count }) {
            return app
        }
        guard let url = Computer.findApp(name) else { throw ActionError("No app called \"\(name)\" is installed") }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.hides = false
        let app = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        return app
    }

    // MARK: Reading

    /// The app's controls and text, numbered, from all its windows, front one first.
    func elements(of name: String) async throws -> String {
        let app = try await app(name)
        if StrayClick.promptOwners.contains(app.executableURL?.lastPathComponent ?? app.localizedName ?? "") {
            throw ActionError("That is a macOS permission or password prompt. Only he answers those. Tell him it's waiting for him.")
        }
        let pid = app.processIdentifier
        let found = await Task.detached(priority: .userInitiated) { Self.walk(pid: pid) }.value
        items = found
        itemsApp = pid
        guard !found.isEmpty else {
            return "\(app.localizedName ?? name) shows nothing readable. Its window may be closed or it doesn't support Accessibility; use run_applescript or the screen tools."
        }
        let lines = found.enumerated().map { "\($0.offset) \($0.element.role) \"\($0.element.label)\"" }
        return "\(app.localizedName ?? name), in the background:\n" + lines.joined(separator: "\n")
    }

    /// Blocking: one app's tree, breadth first, with a time budget.
    nonisolated private static func walk(pid: pid_t) -> [Item] {
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        var windows: [AXUIElement] = attribute(kAXWindowsAttribute, of: root) ?? []
        if let focused: AXUIElement = attribute(kAXFocusedWindowAttribute, of: root) {
            windows.removeAll { CFEqual($0, focused) }
            windows.insert(focused, at: 0)
        }
        var queue = windows
        var next = 0
        var found: [Item] = []
        let deadline = Date().addingTimeInterval(2)
        while next < queue.count, found.count < maxItems, Date() < deadline {
            let element = queue[next]
            next += 1
            let role: String = attribute(kAXRoleAttribute, of: element) ?? ""
            if actionable.contains(role), let label = label(of: element, role: role),
               !found.contains(where: { $0.role == role && $0.label == label }) {
                found.append(Item(element: element, role: String(role.dropFirst(2)), label: label))
            }
            let children: [AXUIElement] = attribute(kAXChildrenAttribute, of: element) ?? []
            queue += children.prefix(200)
        }
        return found
    }

    nonisolated private static func label(of element: AXUIElement, role: String) -> String? {
        let subrole: String? = attribute(kAXSubroleAttribute, of: element)
        if subrole == "AXSecureTextField" { return "password field" }
        var texts: [String] = [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute].compactMap { attribute($0, of: element) }
        if role == "AXStaticText", let value: String = attribute(kAXValueAttribute, of: element) { texts.insert(value, at: 0) }
        if let text = texts.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }).first(where: { !$0.isEmpty }) {
            return String(text.prefix(80))
        }
        return role.hasPrefix("AXText") || role == "AXSearchField" || role == "AXComboBox" ? "unlabeled field" : nil
    }

    nonisolated private static func attribute<T>(_ name: String, of element: AXUIElement) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? T
    }

    // MARK: Acting

    private func item(_ id: Int) throws -> Item {
        guard items.indices.contains(id) else { throw ActionError("No element \(id). Call app_elements again; numbers change when the app does.") }
        return items[id]
    }

    /// Presses a button, link, menu item or row without the mouse.
    func label(_ id: Int) -> String? { (try? item(id))?.label }

    func press(_ id: Int) throws -> String {
        let item = try item(id)
        let actions = Self.actions(of: item.element)
        let action = [kAXPressAction, kAXConfirmAction, kAXPickAction, "AXOpen"].first { actions.contains($0) }
        if let action, AXUIElementPerformAction(item.element, action as CFString) == .success {
            return "Pressed \(item.role) \"\(item.label)\" in the background"
        }
        // Rows and cells select instead.
        if AXUIElementSetAttributeValue(item.element, kAXSelectedAttribute as CFString, kCFBooleanTrue) == .success {
            return "Selected \(item.role) \"\(item.label)\" in the background"
        }
        throw ActionError("\(item.role) \"\(item.label)\" can't be pressed in the background. Try run_applescript, or the screen tools.")
    }

    /// Writes into a field without the keyboard: replaces its text, or adds to it.
    func setText(_ id: Int, _ text: String, append: Bool) throws -> String {
        let item = try item(id)
        guard item.label != "password field" else { throw ActionError("Never type into password fields.") }
        AXUIElementSetAttributeValue(item.element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        let old: String = append ? (Self.attribute(kAXValueAttribute, of: item.element) ?? "") : ""
        let new = old.isEmpty ? text : old + (old.hasSuffix(" ") || old.hasSuffix("\n") ? "" : " ") + text
        guard AXUIElementSetAttributeValue(item.element, kAXValueAttribute as CFString, new as CFTypeRef) == .success else {
            throw ActionError("That field won't take text in the background. Try app_keys after focusing it, or the screen tools.")
        }
        return "Wrote into \(item.role) \"\(item.label)\" in the background"
    }

    /// Keys sent to one app only, which works even while it is behind other windows.
    func keys(_ name: String, combo text: String?, typing: String?) async throws -> String {
        let blocked = ["terminal", "iterm", "warp", "ghostty", "kitty", "alacritty", "system settings", "keychain", "1password"]
        if let hit = blocked.first(where: { name.lowercased().contains($0) }) {
            throw ActionError("Jarvis doesn't send keys to \(hit). Ask the back office with ask_jarvis instead.")
        }
        let app = try await app(name)
        let pid = app.processIdentifier
        let source = CGEventSource(stateID: .privateState)
        if let typing, !typing.isEmpty {
            for chunk in typing.chunked(16) {
                let units = Array(chunk.utf16)
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                    event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                    event?.setIntegerValueField(.eventSourceUserData, value: Computer.eventTag)
                    event?.postToPid(pid)
                }
                try await Task.sleep(nanoseconds: 8_000_000)
            }
        }
        if let text, !text.isEmpty {
            let combo = try Keys.parse(text)
            var flags = CGEventFlags()
            for name in combo.modifiers { flags.insert(Keys.modifiers[name]!.flag) }
            if let key = combo.key, let code = Keys.codes[key] {
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
                    event?.flags = flags
                    event?.setIntegerValueField(.eventSourceUserData, value: Computer.eventTag)
                    event?.postToPid(pid)
                }
            }
        }
        return "Sent to \(app.localizedName ?? name) in the background"
    }

    nonisolated private static func actions(of element: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success else { return [] }
        return names as? [String] ?? []
    }

    // MARK: AppleScript

    /// Runs AppleScript, for apps that can be driven without their windows (Messages, Mail,
    /// Notes, Calendar, Reminders, Safari, Chrome, Finder, Music). macOS asks the user once per app.
    func appleScript(_ source: String, confirmed: Bool) async throws -> String {
        try Self.check(source, confirmed: confirmed)
        for name in Self.targets(of: source) {
            guard let url = Computer.findApp(name), let id = Bundle(url: url)?.bundleIdentifier,
                  NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty else { continue }
            // Permission can only be checked on a running app, so it starts hidden first.
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            config.hides = true
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: config)
            try? await Task.sleep(nanoseconds: 800_000_000)
        }
        if let blocked = Self.targets(of: source).first(where: { !Self.mayAutomate($0) }) {
            throw ActionError("Jarvis isn't allowed to control \(blocked) yet, and running this would put a permission prompt in front of him. Do it another way, or tell him he can allow it in System Settings > Privacy & Security > Automation.")
        }
        return try await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-"]
            let input = Pipe(), output = Pipe(), errors = Pipe()
            process.standardInput = input
            process.standardOutput = output
            process.standardError = errors
            try process.run()
            input.fileHandleForWriting.write(Data(source.utf8))
            try? input.fileHandleForWriting.close()
            // A script that hangs is usually waiting on an app's dialog; 30 s of silence cost more than a retry.
            let limit = 15.0
            let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + limit, execute: timer)
            let out = output.fileHandleForReading.readDataToEndOfFile()
            let err = errors.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            timer.cancel()
            if process.terminationReason == .uncaughtSignal {
                throw ActionError("AppleScript stopped after \(Int(limit)) s with no answer. The app may be showing a dialog or a permission prompt; look at the screen or try another way.")
            }
            guard process.terminationStatus == 0 else {
                throw ActionError("AppleScript failed: \(String(decoding: err, as: UTF8.self).prefix(400))")
            }
            let text = String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? "done" : String(text.prefix(3000))
        }.value
    }

    /// The apps a script talks to, by the name it uses.
    nonisolated static func targets(of source: String) -> [String] {
        let pattern = #"tell\s+(?:application|app)\s+"([^"]+)""#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let range = NSRange(source.startIndex..., in: source)
        var seen: [String] = []
        for match in regex.matches(in: source, range: range) {
            if let r = Range(match.range(at: 1), in: source), !seen.contains(String(source[r])) { seen.append(String(source[r])) }
        }
        return seen
    }

    /// False only when macOS would ask him first. An app that still isn't running can't be
    /// checked, so it passes; the click and key guards still keep Jarvis off that prompt.
    nonisolated static func mayAutomate(_ name: String) -> Bool {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: name) ?? Computer.findApp(name),
              let id = Bundle(url: url)?.bundleIdentifier else { return true }
        let target = NSAppleEventDescriptor(bundleIdentifier: id)
        guard let desc = target.aeDesc else { return true }
        return AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, false) != OSStatus(errAEEventWouldRequireUserConsent)
    }

    /// Scripts can reach far past one app, so some things are never allowed and some need
    /// the user's yes first.
    static func check(_ source: String, confirmed: Bool) throws {
        let text = source.lowercased()
        let banned = ["do shell script", "application \"terminal\"", "application \"iterm", "app \"terminal\"", "keystroke", "key code",
                      "system preferences", "system settings", "keychain", "administrator privileges"]
        if let hit = banned.first(where: { text.contains($0) }) {
            throw ActionError("Scripts can't use \(hit). Use the other tools, or ask_jarvis.")
        }
        let risky = ["send", "delete", "empty trash", "move to trash", "remove", "purchase", "buy"]
        if !confirmed, let hit = risky.first(where: { text.range(of: "\\b\($0)\\b", options: .regularExpression) != nil }) {
            throw ActionError("This script would \(hit). If it's a message to a client, lead, investor or anyone outside, money, or hard to undo, ask the user first and run it again with confirmed true after their yes. If it's a personal message he asked you to send, run it again with confirmed true.")
        }
    }

    // MARK: Sharing the real mouse

    /// Seconds since the user last touched the real mouse or keyboard. Jarvis's own events don't count.
    nonisolated static var userIdle: Double {
        CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!)
    }

    /// Before the real mouse or keyboard is used: waits for a short lull in the user's own input,
    /// so Jarvis never fights them for the cursor mid-move. Gives up waiting after a few seconds.
    static func waitForLull(_ seconds: Double = 0.7, atMost limit: Double = 6) async {
        let start = Date()
        while userIdle < seconds, Date().timeIntervalSince(start) < limit {
            try? await Task.sleep(nanoseconds: 120_000_000)
        }
    }
}

private extension String {
    func chunked(_ size: Int) -> [String] {
        var result: [String] = []
        var current = ""
        for character in self {
            current.append(character)
            if current.count == size { result.append(current); current = "" }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }
}
