import Foundation
import Security

/// A few of Gemini's prebuilt voices, under the names ChromePilot uses for them.
enum Voice: String, CaseIterable {
    case charon = "Charon", orus = "Orus", puck = "Puck", kore = "Kore", aoede = "Aoede", zephyr = "Zephyr"

    var title: String {
        switch self {
        case .charon: return "Sage"
        case .orus: return "Stone"
        case .puck: return "Joy"
        case .kore: return "Atlas"
        case .aoede: return "Melody"
        case .zephyr: return "Sunny"
        }
    }

    var character: String {
        switch self {
        case .charon: return "Smart"
        case .orus: return "Calm"
        case .puck: return "Happy"
        case .kore: return "Strong"
        case .aoede: return "Light"
        case .zephyr: return "Bright"
        }
    }
}

/// User preferences. The API key lives in the Keychain, everything else in UserDefaults.
enum Settings {
    private static let defaults = UserDefaults.standard

    static func registerDefaults() {
        defaults.register(defaults: ["voiceOutput": true])
    }

    /// On: Jarvis speaks. Off: it stays silent and its words appear under the cursor.
    static var voiceOutput: Bool {
        get { defaults.bool(forKey: "voiceOutput") }
        set { defaults.set(newValue, forKey: "voiceOutput") }
    }

    static var voice: Voice {
        get { defaults.string(forKey: "voice").flatMap(Voice.init) ?? .charon }
        set { defaults.set(newValue.rawValue, forKey: "voice") }
    }

    /// Whether saying the name connects a disconnected call. Off unless asked for, because
    /// it keeps the mic, and macOS's mic indicator, on after hanging up.
    static var wakeWord: Bool {
        get { defaults.bool(forKey: "wakeWhileDisconnected") }
        set { defaults.set(newValue, forKey: "wakeWhileDisconnected") }
    }

    /// The Jarvis home thread that big jobs are handed to. Nil until the user sets it.
    static var jarvisHomeThread: String? {
        get { defaults.string(forKey: "jarvisHomeThread").flatMap { $0.isEmpty ? nil : $0 } }
        set { defaults.set(newValue?.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "jarvisHomeThread") }
    }

    /// How loud Jarvis talks, 0 to 1. Quiet by default: it sits right next to you.
    static var voiceVolume: Float {
        get { (defaults.object(forKey: "voiceVolume") as? NSNumber)?.floatValue ?? 0.45 }
        set { defaults.set(max(0.05, min(1, newValue)), forKey: "voiceVolume") }
    }

    // MARK: Voice and knowledge from ~/.config/open-jarvis

    /// ElevenLabs' premade "George" voice (British, calm). Set ELEVENLABS_VOICE_ID for your own.
    static let jarvisVoiceID = "JBFqnCBsd6RMkjVDRZzb"

    // MARK: Who Jarvis works for (~/.config/open-jarvis/jarvis.env)

    /// JARVIS_USER_NAME, e.g. "Dana Cruz". Used in prompts, greetings and meeting notes.
    static var userName: String { config("JARVIS_USER_NAME") ?? "the user" }
    static var firstName: String { userName == "the user" ? "there" : String(userName.split(separator: " ").first ?? "there") }

    /// JARVIS_ABOUT, one sentence such as "She runs Acme, a 12-person HVAC company in Austin."
    /// Returned with a leading space so prompts can append it after a sentence.
    static var aboutLine: String { config("JARVIS_ABOUT").map { " " + $0 } ?? "" }

    /// JARVIS_VOCABULARY, comma separated names dictation should know (your name, company, clients, tools).
    static var vocabulary: [String] {
        let words = (config("JARVIS_VOCABULARY") ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let name = userName == "the user" ? [] : userName.split(separator: " ").map(String.init)
        return Array(Set(words + name)).sorted()
    }

    static var elevenLabsKey: String? { config("ELEVENLABS_API_KEY") }
    static var elevenLabsVoice: String { config("ELEVENLABS_VOICE_ID") ?? jarvisVoiceID }
    static var elevenLabsModel: String { config("ELEVENLABS_MODEL_ID") ?? "eleven_flash_v2_5" }

    /// What Jarvis knows about the user: ~/.config/open-jarvis/profile.md, if it is there.
    static var profile: String? {
        let file = configFolder.appendingPathComponent("profile.md")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(16000))
    }

    static let configFolder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/open-jarvis", isDirectory: true)
    static let supportFolder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Open Jarvis", isDirectory: true)

    /// A value from the environment or from ~/.config/open-jarvis/jarvis.env.
    static func config(_ name: String, environment: [String: String] = ProcessInfo.processInfo.environment,
                       file: URL = configFolder.appendingPathComponent("jarvis.env")) -> String? {
        if let value = environment[name], !value.isEmpty { return value }
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        return envValue(name, in: text)
    }

    /// Jarvis prefers background tools and leaves the real mouse alone while the user works.
    static var sideBySide: Bool {
        get { defaults.object(forKey: "sideBySide") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "sideBySide") }
    }

    /// The screen's edges glow in the mode's color during a call, and brainstorm ideas burst onto it.
    static var screenGlow: Bool {
        get { defaults.object(forKey: "screenGlow") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "screenGlow") }
    }

    /// Chimes for wake, done, failed, needs-you and screen steps.
    static var sounds: Bool {
        get { defaults.object(forKey: "sounds") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "sounds") }
    }

    static var personality: Personality {
        get { defaults.string(forKey: "personality").flatMap(Personality.init(rawValue:)) ?? .normal }
        set { defaults.set(newValue.rawValue, forKey: "personality") }
    }

    /// From 10 PM to 7 AM Jarvis talks softer and shorter.
    static var whisperAtNight: Bool {
        get { defaults.object(forKey: "whisperAtNight") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "whisperAtNight") }
    }

    /// Small cards at the screen's edge when a background job finishes.
    static var toasts: Bool {
        get { defaults.object(forKey: "toasts") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "toasts") }
    }

    /// The glass strip at the top left: time, timers, streak, to-dos.
    static var hud: Bool {
        get { defaults.bool(forKey: "hud") }
        set { defaults.set(newValue, forKey: "hud") }
    }

    /// A short welcome card the first time he's at the Mac each morning.
    static var morningWelcome: Bool {
        get { defaults.object(forKey: "morningWelcome") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "morningWelcome") }
    }

    /// Hands-free: he's away from the screen, so everything is said, nothing shown.
    static var walkMode: Bool {
        get { defaults.bool(forKey: "walkMode") }
        set { defaults.set(newValue, forKey: "walkMode") }
    }

    static var glossaryFile: URL { configFolder.appendingPathComponent("glossary.md") }

    /// His words and nicknames: ~/.config/open-jarvis/glossary.md, one "term: meaning" per line.
    static var glossary: String? {
        guard let text = try? String(contentsOf: glossaryFile, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.suffix(4000))
    }

    // MARK: Mode

    static var mode: Mode {
        get { defaults.string(forKey: "mode").flatMap(Mode.init(rawValue:)) ?? .assist }
        set { defaults.set(newValue.rawValue, forKey: "mode") }
    }

    /// Haiku picks the mode for each request. Picking a mode by hand turns it off.
    static var autoRoute: Bool {
        get { defaults.object(forKey: "autoRoute") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "autoRoute") }
    }

    // MARK: Brain

    /// Which model runs Jarvis. Claude unless the user picked Gemini.
    static var engine: Engine {
        get { defaults.string(forKey: "engine").flatMap(Engine.init) ?? .claude }
        set { defaults.set(newValue.rawValue, forKey: "engine") }
    }

    /// The Claude model that drives the Mac. Sonnet by default: much quicker per step than
    /// Opus, and clicking through apps rarely needs Opus's depth. JARVIS_MODEL in jarvis.env
    /// switches it (claude-opus-5-5 for the old behavior).
    static var claudeModel: String { config("JARVIS_MODEL") ?? "claude-sonnet-5-5" }

    // MARK: API keys

    private static func keyQuery(_ engine: Engine) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "local.jarvis.mac",
            kSecAttrAccount as String: engine == .claude ? "anthropic-api-key" : "gemini-api-key",
        ]
    }

    /// Cached so a rebuilt (re-signed) app asks for Keychain access at most once per launch.
    private static var cachedKeys: [Engine: String] = [:]

    /// The key for the brain in use.
    static var apiKey: String? { key(for: engine) }

    static func key(for engine: Engine) -> String? {
        if let cached = cachedKeys[engine] { return cached }
        var query = keyQuery(engine)
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        var key: String?
        if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data {
            key = String(data: data, encoding: .utf8)
        }
        if key?.isEmpty != false, engine == .claude { key = anthropicKeyFromConfig() }
        guard let key, !key.isEmpty else { return nil }
        cachedKeys[engine] = key
        return key
    }

    /// The key the rest of Jarvis already uses: ANTHROPIC_API_KEY in the environment or in
    /// ~/.config/open-jarvis/jarvis.env (KEY=value lines, readable only by the user).
    static func anthropicKeyFromConfig(environment: [String: String] = ProcessInfo.processInfo.environment,
                                       file: URL = configFolder.appendingPathComponent("jarvis.env")) -> String? {
        config("ANTHROPIC_API_KEY", environment: environment, file: file)
    }

    static func envValue(_ name: String, in text: String) -> String? {
        for raw in text.split(whereSeparator: \.isNewline) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("export ") { line = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
            guard line.hasPrefix(name + "=") else { continue }
            let value = line.dropFirst(name.count + 1).trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            return value.isEmpty ? nil : value
        }
        return nil
    }

    /// Saves the key for the brain in use.
    static func saveAPIKey(_ key: String) -> Bool {
        let query = keyQuery(engine)
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = Data(key.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { return false }
        cachedKeys[engine] = key
        return true
    }

    /// Asks the brain in use whether the key works. A problem to show, or nil.
    static func checkKey(_ key: String) async -> String? {
        engine == .claude ? await ClaudeClient.checkKey(key) : await LiveClient.checkKey(key)
    }
}

/// How Jarvis behaves on a call.
enum Mode: String, CaseIterable, Sendable {
    /// Talk to it and it does things and answers.
    case assist
    /// Heads down: dictation goes into the focused field, commands just happen, it stays quiet.
    case work
    /// Thinking out loud about the business: it talks back with insights and questions.
    case brainstorm
    /// Learning: slow, one step at a time, with a calculator and worked solutions.
    case study

    var title: String {
        switch self {
        case .assist: return "Assist"
        case .work: return "Work"
        case .brainstorm: return "Plan"
        case .study: return "Study"
        }
    }

    var help: String {
        switch self {
        case .assist: return "Talk to Jarvis: it does things and answers."
        case .work: return "Dictate into any field and give commands. Jarvis stays quiet."
        case .brainstorm: return "Plan and brainstorm out loud. Jarvis talks it through, draws it on the board and takes notes."
        case .study: return "Learn something. Jarvis goes slowly, one step at a time, quizzes you and does the math."
        }
    }

    var icon: String {
        switch self {
        case .assist: return "sparkles"
        case .work: return "keyboard.fill"
        case .brainstorm: return "lightbulb.fill"
        case .study: return "graduationcap.fill"
        }
    }

    /// Spoken words, as the user might say them to switch.
    init?(spoken: String) {
        let text = spoken.lowercased()
        if text.contains("study") || text.contains("learn") || text.contains("homework") || text.contains("math") { self = .study }
        else if text.contains("brainstorm") || text.contains("idea") || text.contains("plan") || text.contains("think") { self = .brainstorm }
        else if text.contains("work") || text.contains("focus") || text.contains("dictat") { self = .work }
        else if text.contains("assist") || text.contains("normal") || text.contains("regular") { self = .assist }
        else { return nil }
    }
}

enum Engine: String, CaseIterable {
    case claude, gemini

    var name: String { self == .claude ? "Claude" : "Gemini" }
    var keyPage: URL {
        URL(string: self == .claude ? "https://platform.claude.com/settings/keys" : "https://aistudio.google.com/apikey")!
    }
}
