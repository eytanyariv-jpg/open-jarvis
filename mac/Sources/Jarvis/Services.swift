import AppKit

/// "Ask Jarvis" and "Rewrite in my voice" in the Services menu (right-click any selected text,
/// in any app). Registered by NSServices in Info.plist; macOS lists them after the app's first run.
@MainActor
final class ServicesProvider: NSObject {
    private let ask: (String) -> Void

    init(ask: @escaping (String) -> Void) {
        self.ask = ask
    }

    nonisolated static func request(for text: String, rewrite: Bool) -> String {
        let clipped = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(6000))
        return rewrite
            ? "Rewrite the text I selected in my own voice (short, plain, natural), then copy the new version to the clipboard and tell me in three words. The text:\n\n\(clipped)"
            : "I selected this text in the front app. Help me with it: if it is a question answer it, if it is an email or message suggest a reply, otherwise explain it in two sentences. The text:\n\n\(clipped)"
    }

    @objc func askJarvis(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        handle(pasteboard, rewrite: false, error: error)
    }

    @objc func rewriteInMyVoice(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        handle(pasteboard, rewrite: true, error: error)
    }

    private func handle(_ pasteboard: NSPasteboard, rewrite: Bool, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let text = pasteboard.string(forType: .string), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            error.pointee = "No text was selected." as NSString
            return
        }
        ask(Self.request(for: text, rewrite: rewrite))
    }
}
