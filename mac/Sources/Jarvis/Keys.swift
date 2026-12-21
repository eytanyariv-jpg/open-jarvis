import CoreGraphics

/// Key names the model may use, mapped to virtual key codes.
enum Keys {
    static let modifiers: [String: (code: CGKeyCode, flag: CGEventFlags)] = [
        "cmd": (55, .maskCommand), "shift": (56, .maskShift), "option": (58, .maskAlternate), "ctrl": (59, .maskControl),
        "fn": (63, .maskSecondaryFn),
    ]

    static let codes: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
        "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25,
        "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38,
        "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50, " ": 49,
        "enter": 36, "tab": 48, "backspace": 51, "escape": 53, "forwarddelete": 117, "home": 115, "end": 119,
        "pageup": 116, "pagedown": 121, "left": 123, "right": 124, "down": 125, "up": 126,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101, "f10": 109,
        "f11": 103, "f12": 111,
    ]

    /// Other names for the same keys. Every key has one name from here on, so that "command"
    /// lets go of a held "cmd".
    private static let aliases = [
        "command": "cmd", "meta": "cmd", "super": "cmd", "opt": "option", "alt": "option", "control": "ctrl",
        "return": "enter", "delete": "backspace", "esc": "escape", "space": " ", "spacebar": " ",
        "arrowleft": "left", "arrowright": "right", "arrowdown": "down", "arrowup": "up",
        "minus": "-", "equal": "=", "equals": "=", "comma": ",", "period": ".", "slash": "/",
    ]

    /// What a real keyboard sends along with arrows, F-keys and the like. Apps don't care, but
    /// macOS ignores its own shortcuts without it: Ctrl+arrow between Spaces, F11, Ctrl+Up.
    static func hardwareFlags(for code: CGKeyCode) -> CGEventFlags {
        switch code {
        case 123, 124, 125, 126: return [.maskSecondaryFn, .maskNumericPad]
        case 122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 115, 116, 117, 119, 121: return .maskSecondaryFn
        default: return []
        }
    }

    private static let shifted: [Character: String] = [
        "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0",
        "_": "-", "+": "=", "{": "[", "}": "]", "|": "\\", ":": ";", "\"": "'", "<": ",", ">": ".", "?": "/", "~": "`",
    ]

    /// The physical key behind a character on a US keyboard, if there is one.
    static func stroke(for character: Character) -> (code: CGKeyCode, shift: Bool)? {
        if let base = shifted[character] { return codes[base].map { ($0, true) } }
        guard character.isASCII, let code = codes[character.lowercased()] else { return nil }
        return (code, character.isUppercase)
    }

    struct Combo: Equatable {
        var modifiers: [String] = []
        var key: String?
    }

    /// Parses "cmd+shift+t", "enter" or "cmd++".
    static func parse(_ text: String) throws -> Combo {
        var names = text.lowercased().split(separator: "+", omittingEmptySubsequences: true)
            .map { $0.count == 1 ? String($0) : $0.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "_", with: "") }
        // "+" itself is shift+= on a US layout.
        if text == "+" || text.hasSuffix("++") { names.append("plus") }
        names = names.flatMap { $0 == "plus" ? ["shift", "="] : [aliases[$0] ?? $0] }
        var combo = Combo()
        for name in names {
            if modifiers[name] != nil {
                if !combo.modifiers.contains(name) { combo.modifiers.append(name) }
            } else if codes[name] != nil, combo.key == nil {
                combo.key = name
            } else {
                throw ActionError(combo.key == nil ? "Unknown key \"\(name)\"" : "Only one non-modifier key is allowed in \"\(text)\"")
            }
        }
        guard combo.key != nil || !combo.modifiers.isEmpty else { throw ActionError("No key given") }
        return combo
    }
}
