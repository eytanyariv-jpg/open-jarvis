import AppKit
import ApplicationServices
import Foundation

/// Logins from the user's 1Password, through its official `op` command. Jarvis can list item
/// names and fill a login into the field that has the cursor, but the password itself never
/// reaches Claude, a log or a file: it goes from 1Password straight into the field. 1Password
/// asks the user to unlock (Touch ID) as it sees fit.
enum Passwords {
    struct Login: Equatable, Sendable { let id: String; let title: String; let site: String? }

    /// Names and sites only.
    static func find(_ query: String) async throws -> [Login] {
        let output = try await op(["item", "list", "--categories", "Login", "--format", "json"])
        guard let data = output.data(using: .utf8),
              let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw ActionError(output.contains("not signed in") || output.contains("sign in")
                ? "1Password is locked or the CLI isn't connected. Ask the user to unlock 1Password and turn on Settings > Developer > Integrate with 1Password CLI."
                : "1Password didn't answer: \(output.prefix(200))")
        }
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        return items.compactMap { item -> Login? in
            guard let id = item["id"] as? String, let title = item["title"] as? String else { return nil }
            let site = ((item["urls"] as? [[String: Any]])?.first?["href"] as? String)
            let haystack = (title + " " + (site ?? "")).lowercased()
            return words.isEmpty || words.allSatisfy(haystack.contains) ? Login(id: id, title: title, site: site) : nil
        }
    }

    /// Types the username or password of one item into the focused field. Returns nothing secret.
    @MainActor static func fill(_ item: String, field: String) async throws -> String {
        let wanted = field.lowercased().contains("user") || field.lowercased().contains("email") ? "username" : "password"
        // One login, by its id from here on: the site that is checked and the password that is
        // filled must come from the same one.
        let login = try pick(item, from: try await find(item))
        let savedHost = login.site.flatMap(host)
        try await checkTarget(savedHost: savedHost, wanted: wanted)
        let value = try await op(["item", "get", login.id, "--fields", "label=\(wanted)", "--reveal"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.hasPrefix("[ERROR]") else {
            throw ActionError("1Password has no \(wanted) for \"\(login.title)\", or it's locked.")
        }
        // The user may have clicked elsewhere while unlocking 1Password: check again.
        try await checkTarget(savedHost: savedHost, wanted: wanted)
        type(value)
        return "Filled the \(wanted) for \(login.title). The value was not shown to you."
    }

    /// The login a name means: that exact title, else the same one in other capitals, else the
    /// only match. Never a guess between several.
    static func pick(_ name: String, from logins: [Login]) throws -> Login {
        let same = logins.filter { $0.title == name }
        let alike = logins.filter { $0.title.caseInsensitiveCompare(name) == .orderedSame }
        let found = !same.isEmpty ? same : !alike.isEmpty ? alike : logins
        guard let first = found.first else { throw ActionError("1Password has no login called \"\(name)\". Use find_login to see the names.") }
        guard found.count == 1 else {
            let names = found.prefix(5).map { $0.title + ($0.site.flatMap(host).map { " (\($0))" } ?? "") }.joined(separator: ", ")
            throw ActionError("More than one login fits \"\(name)\": \(names). Ask the user which one.")
        }
        return first
    }

    private static let browsers: Set<String> = [
        "com.apple.Safari", "com.google.Chrome", "company.thebrowser.Browser", "com.brave.Browser", "com.microsoft.edgemac",
        "com.operasoftware.Opera", "com.operasoftware.OperaGX", "org.mozilla.firefox", "com.vivaldi.Vivaldi", "com.kagi.kagimacOS",
        "app.zen-browser.zen", "com.google.Chrome.canary", "org.chromium.Chromium",
    ]

    /// Enforced here, not just asked of the model: a password only goes into a real password
    /// field, and in a browser only on the site saved with the login.
    @MainActor private static func checkTarget(savedHost: String?, wanted: String) async throws {
        guard let app = NSWorkspace.shared.frontmostApplication else { throw ActionError("No app is in front.") }
        let (role, subrole) = focusedRole(pid: app.processIdentifier)
        if wanted == "password" {
            guard subrole == "AXSecureTextField" else {
                throw ActionError("The cursor isn't in a password field. Click the password box first.")
            }
        } else {
            guard ["AXTextField", "AXComboBox", "AXSearchField"].contains(role) || subrole == "AXSecureTextField" || role == "AXTextArea" else {
                throw ActionError("The cursor isn't in a text field. Click the username box first.")
            }
        }
        let bundle = app.bundleIdentifier ?? ""
        guard let browser = browserScript(bundle) else {
            if browsers.contains(bundle) || app.localizedName?.lowercased().contains("browser") == true {
                throw ActionError("Jarvis can't check the page address in \(app.localizedName ?? "this browser"), so it won't fill logins there. Use Safari or Chrome.")
            }
            return
        }
        guard let page = try? await BackgroundHands().appleScript(browser, confirmed: false), let pageHost = host(page) else {
            throw ActionError("Couldn't read the page address, so the login wasn't filled.")
        }
        guard let savedHost else {
            throw ActionError("That login has no website saved in 1Password, so Jarvis won't fill it in a browser.")
        }
        guard sameSite(pageHost, savedHost) else {
            throw ActionError("This page (\(pageHost)) isn't the site saved for that login (\(savedHost)). Not filled.")
        }
    }

    static func host(_ address: String) -> String? {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = URL(string: trimmed.contains("://") ? trimmed : "https://" + trimmed)
        return url?.host?.lowercased()
    }

    /// The page must be the saved host or a subdomain of it: accounts.google.com matches a
    /// login saved for google.com, but nothing else on a shared domain like vercel.app or co.uk.
    static func sameSite(_ page: String, _ saved: String) -> Bool {
        func bare(_ host: String) -> String { host.hasPrefix("www.") ? String(host.dropFirst(4)) : host }
        let page = bare(page), saved = bare(saved)
        return page == saved || page.hasSuffix("." + saved)
    }

    private static func browserScript(_ bundle: String) -> String? {
        switch bundle {
        case "com.apple.Safari": return "tell application \"Safari\" to get URL of front document"
        case "com.google.Chrome": return "tell application \"Google Chrome\" to get URL of active tab of front window"
        case "company.thebrowser.Browser": return "tell application \"Arc\" to get URL of active tab of front window"
        case "com.brave.Browser": return "tell application \"Brave Browser\" to get URL of active tab of front window"
        case "com.microsoft.edgemac": return "tell application \"Microsoft Edge\" to get URL of active tab of front window"
        default: return nil
        }
    }

    private static func focusedRole(pid: pid_t) -> (String, String) {
        let app = AXUIElementCreateApplication(pid)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return ("", "") }
        let element = focused as! AXUIElement
        var role: CFTypeRef?, subrole: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
        AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole)
        return ((role as? String) ?? "", (subrole as? String) ?? "")
    }

    private static func type(_ text: String) {
        let source = CGEventSource(stateID: .privateState)
        for character in text {
            let units = Array(String(character).utf16)
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                event?.setIntegerValueField(.eventSourceUserData, value: Computer.eventTag)
                event?.post(tap: .cghidEventTap)
            }
        }
    }

    private static func op(_ args: [String]) async throws -> String {
        let output = try await Tools.run("command -v op >/dev/null || { echo 'NO_OP'; exit 0; }; op \"$@\"", args: args, timeout: 60)
        if output.hasPrefix("NO_OP") {
            throw ActionError("The 1Password CLI isn't installed. Ask the user to run: brew install 1password-cli, then turn on 1Password > Settings > Developer > Integrate with 1Password CLI.")
        }
        return output
    }
}
