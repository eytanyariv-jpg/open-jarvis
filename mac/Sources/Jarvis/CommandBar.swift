import AppKit
import Carbon.HIToolbox
import SwiftUI

/// One system-wide shortcut. Carbon, because it is the only way that also keeps the keys from
/// reaching the front app, and it needs no permission.
final class HotKey {
    /// In words, because not everyone reads ⌥⇧.
    static let label = "option shift space"

    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let id: UInt32
    private let action: () -> Void
    private let release: (() -> Void)?

    /// Option+Shift+Space unless told otherwise. Nil when another app has it. With `release`,
    /// it also hears the key coming back up, for holding it down.
    init?(key: Int = kVK_Space, id: UInt32 = 1, release: (() -> Void)? = nil, _ action: @escaping () -> Void) {
        self.action = action
        self.release = release
        self.id = id
        var kinds = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        // Every handler hears every shortcut of this app; each answers only to its own.
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let context, let event else { return OSStatus(eventNotHandledErr) }
            var hit = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hit)
            let me = Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue()
            guard hit.id == me.id else { return OSStatus(eventNotHandledErr) }
            if GetEventKind(event) == UInt32(kEventHotKeyReleased) { me.release?() } else { me.action() }
            return noErr
        }, release == nil ? 1 : 2, &kinds, Unmanaged.passUnretained(self).toOpaque(), &handler)
        let hotKeyID = EventHotKeyID(signature: 0x5350_4456, id: id) // "SPDV"
        guard RegisterEventHotKey(UInt32(key), UInt32(optionKey | shiftKey), hotKeyID, GetApplicationEventTarget(), 0, &hotKey) == noErr else {
            return nil
        }
    }

    deinit {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
    }
}

/// The text box for when talking is awkward, or a way to connect while no call is up. Takes the
/// keyboard without making Jarvis the front app, and gives it back on closing.
@MainActor
final class CommandBar {
    private final class Window: NSPanel {
        var onClose: (() -> Void)?
        override var canBecomeKey: Bool { true }
        override func cancelOperation(_ sender: Any?) { onClose?() }
    }

    private var window: Window?
    private var outsideClicks: Any?
    var isOpen: Bool { window != nil }

    func open<V: View>(_ view: V) {
        close()
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        host.sizingOptions = []
        let mouse = NSEvent.mouseLocation
        let area = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.visibleFrame ?? .zero
        let window = Window(contentRect: CGRect(x: area.midX - size.width / 2, y: area.minY + area.height * 0.16, width: size.width, height: size.height),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.contentView = host
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = .popUpMenu
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.onClose = { [weak self] in self?.close() }
        window.makeKeyAndOrderFront(nil)
        self.window = window
        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    func close() {
        if let outsideClicks { NSEvent.removeMonitor(outsideClicks) }
        outsideClicks = nil
        window?.orderOut(nil)
        window = nil
    }
}

struct CommandBarView: View {
    @ObservedObject var agent: Agent
    let connect: () -> Void
    let submit: (String) -> Void
    let toggleMic: () -> Void
    let close: () -> Void

    @State private var text = ""
    @FocusState private var focused: Bool

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var micOn: Bool { !agent.quiet }

    private var hint: String {
        let slash = SlashCommand.matches(trimmed)
        if !slash.isEmpty { return slash.prefix(5).map { "/\($0.name) \($0.help.lowercased())" }.joined(separator: "  ·  ") }
        if trimmed.isEmpty, agent.phase == .ready { return micOn ? "The mic is on, so you can also just talk. Type / for shortcuts." : "The mic is off. Replies appear as text under the pointer. Type / for shortcuts." }
        switch agent.phase {
        case .ready: return micOn ? "The mic is on, so you can also just talk." : "The mic is off. Replies appear as text under the pointer."
        case .connecting: return "Connecting… You can already type."
        case .failed(let message): return message
        case .off, .disconnected: return "Press Return to connect."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 12) {
                PointerShape().fill(Brand.gradient).frame(width: 17, height: 17)
                if agent.isOnCall { request } else { offline }
            }
            .frame(height: 30)
            Text(hint).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).padding(.leading, 29)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 13)
        .frame(width: 560)
        .bubble(cornerRadius: 22)
        .padding(28)
    }

    @ViewBuilder private var offline: some View {
        Text("\(WakeListener.name) isn’t connected").font(.system(size: 17)).foregroundStyle(.secondary)
        Spacer()
        Button(action: connect) {
            Text("Connect")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .frame(height: 28)
                .background(Capsule().fill(Brand.flame))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.defaultAction)
    }

    @ViewBuilder private var request: some View {
        TextField("What should \(WakeListener.name) do?", text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: 17))
            .focused($focused)
            .onSubmit(send)
            .onExitCommand(perform: close)
            .onAppear { focused = true }
        Button(action: toggleMic) {
            Image(systemName: micOn ? "mic.fill" : "mic.slash.fill")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(micOn ? AnyShapeStyle(Brand.flame) : AnyShapeStyle(.secondary))
                .frame(width: 30, height: 30)
                .background(Circle().fill(.primary.opacity(0.14)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(micOn ? "Turn the mic off" : "Talk instead")
        .accessibilityLabel(micOn ? "Turn the mic off" : "Talk instead")
        Button(action: send) {
            Image(systemName: "arrow.up")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(Circle().fill(Brand.flame))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .opacity(trimmed.isEmpty ? 0.35 : 1)
        .disabled(trimmed.isEmpty)
        .accessibilityLabel("Send")
    }

    private func send() {
        guard !trimmed.isEmpty else { return }
        submit(SlashCommand.expand(trimmed))
    }
}
