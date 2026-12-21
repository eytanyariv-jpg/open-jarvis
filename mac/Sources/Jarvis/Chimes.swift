import AppKit

/// Small sounds so Jarvis can be heard working without talking: a different one for waking up,
/// a finished request, a failure, a question waiting on him, and a soft tick per screen action.
/// Built-in macOS sounds, quieter than Jarvis's voice, softer still in quiet hours.
@MainActor
enum Chimes {
    enum Kind: CaseIterable {
        case wake, done, failed, needsYou, step, celebrate

        /// macOS system sounds in /System/Library/Sounds.
        var sound: String {
            switch self {
            case .wake: return "Tink"
            case .done: return "Glass"
            case .failed: return "Basso"
            case .needsYou: return "Purr"
            case .step: return "Pop"
            case .celebrate: return "Hero"
            }
        }

        /// Relative to Jarvis's voice volume.
        var loudness: Float {
            switch self {
            case .step: return 0.25
            case .wake, .needsYou: return 0.6
            case .done, .failed, .celebrate: return 0.5
            }
        }
    }

    private static var lastStepAt = Date.distantPast
    private static var lastPlayed: [Kind: Date] = [:]

    static func play(_ kind: Kind, now: Date = Date()) {
        guard Settings.sounds else { return }
        // A burst of clicks would be a rattle, and two "done" chimes in a row mean nothing.
        let gap: TimeInterval = kind == .step ? 0.35 : 1.0
        if let last = lastPlayed[kind], now.timeIntervalSince(last) < gap { return }
        lastPlayed[kind] = now
        guard let sound = NSSound(named: NSSound.Name(kind.sound))?.copy() as? NSSound else { return }
        sound.volume = volume(for: kind, at: now)
        sound.play()
    }

    nonisolated static func volume(for kind: Kind, at date: Date, voice: Float = Settings.voiceVolume) -> Float {
        let quiet: Float = Personality.isQuietHours(date) ? 0.5 : 1
        return max(0.03, min(1, voice * kind.loudness * quiet))
    }
}
