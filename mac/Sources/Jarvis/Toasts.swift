import AppKit
import SwiftUI

/// Respects "Reduce motion" in macOS accessibility settings.
enum Motion {
    @MainActor static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    @MainActor static func spring(_ response: Double = 0.45, damping: Double = 0.82) -> Animation {
        reduced ? .easeInOut(duration: 0.15) : .spring(response: response, dampingFraction: damping)
    }
}

/// Small cards that slide in at the top right of the screen when something finishes in the
/// background (a back office job, a phone task, a payment), instead of a macOS notification.
/// At most three at once; each leaves by itself after a few seconds, or on a click.
@MainActor
final class Toasts: ObservableObject {
    struct Toast: Identifiable, Equatable {
        let id = UUID()
        var title: String
        var detail: String?
        var icon: String
        var tint: Color
    }

    static let shared = Toasts()
    nonisolated static let limit = 3
    nonisolated static let width: CGFloat = 320
    @Published private(set) var items: [Toast] = []
    private var panel: NSPanel?

    func show(_ title: String, detail: String? = nil, icon: String = "checkmark.circle.fill", tint: Color = Brand.flame, seconds: Double = 6) {
        guard Settings.toasts else { return }
        let toast = Toast(title: title, detail: detail.map { Overlay.tail($0, limit: 160) }, icon: icon, tint: tint)
        if panel == nil { makePanel() }
        withAnimation(Motion.spring()) {
            items.insert(toast, at: 0)
            items = Array(items.prefix(Self.limit))
        }
        panel?.orderFrontRegardless()
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
            self?.dismiss(toast.id)
        }
    }

    func dismiss(_ id: UUID) {
        withAnimation(Motion.spring(0.35)) { items.removeAll { $0.id == id } }
        guard items.isEmpty else { return }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard let self, self.items.isEmpty else { return }
            self.panel?.orderOut(nil)
            self.panel = nil
        }
    }

    private func makePanel() {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        let size = CGSize(width: Self.width + 32, height: 300)
        let frame = CGRect(x: screen.visibleFrame.maxX - size.width, y: screen.visibleFrame.maxY - size.height, width: size.width, height: size.height)
        let host = NSHostingView(rootView: ToastStack(model: self))
        host.sizingOptions = []
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = host
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.level = .statusBar
        panel.sharingType = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.setFrame(frame, display: false)
        self.panel = panel
    }
}

private struct ToastStack: View {
    @ObservedObject var model: Toasts

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            ForEach(model.items) { toast in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: toast.icon)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(toast.tint)
                        .frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(toast.title).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                        if let detail = toast.detail {
                            Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(3)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(width: Toasts.width, alignment: .leading)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(toast.tint.opacity(0.35), lineWidth: 1))
                .shadow(color: .black.opacity(0.22), radius: 10, y: 4)
                .onTapGesture { model.dismiss(toast.id) }
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }
}
