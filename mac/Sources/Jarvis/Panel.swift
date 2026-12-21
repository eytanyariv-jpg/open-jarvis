import AppKit
import SwiftUI

/// Liquid Glass on macOS 26, the classic blurred material before that.
/// Looked up by name because the app still builds with older SDKs.
struct Glass: NSViewRepresentable {
    var cornerRadius: CGFloat

    func makeNSView(context: Context) -> NSView {
        if let type = NSClassFromString("NSGlassEffectView") as? NSView.Type {
            let glass = type.init(frame: .zero)
            glass.setValue(cornerRadius, forKey: "cornerRadius")
            return glass
        }
        let blur = NSVisualEffectView()
        blur.material = .popover
        blur.state = .active
        blur.wantsLayer = true
        blur.layer?.cornerRadius = cornerRadius
        blur.layer?.cornerCurve = .continuous
        blur.layer?.masksToBounds = true
        return blur
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

/// The panel that drops down from the menu bar icon.
@MainActor
final class MenuPanel {
    private final class Window: NSPanel {
        var onClose: (() -> Void)?
        override var canBecomeKey: Bool { true }
        override func cancelOperation(_ sender: Any?) { onClose?() }
    }

    /// Room around the panel for its shadow.
    private static let margin: CGFloat = 24

    private var window: Window?
    private var outsideClicks: Any?
    var isOpen: Bool { window != nil }

    func open<V: View>(_ view: V, below button: NSStatusBarButton) {
        close()
        guard let anchor = button.window?.frame, let screen = button.window?.screen ?? NSScreen.main else { return }
        // Taller than the content and see-through below it, so the content can grow and
        // shrink without moving the window. Clicks on the empty part go to what is behind.
        let host = NSHostingView(rootView: view.fixedSize().padding(Self.margin).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top))
        // Measure before switching sizing off; after that the fitting size is zero.
        let width = host.fittingSize.width, visible = screen.visibleFrame
        host.sizingOptions = []
        let x = min(max(anchor.midX - width / 2, visible.minX + 8 - Self.margin), visible.maxX - width - 8 + Self.margin)
        // With a hidden menu bar, as in full screen, the icon reports a place off screen.
        let top = anchor.minY > visible.midY ? min(anchor.minY, screen.frame.maxY) : visible.maxY
        let height = min(760, top - visible.minY)
        let window = Window(contentRect: CGRect(x: x, y: top - height - 6 + Self.margin, width: width, height: height),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.contentView = host
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false // would outline the whole window; the panel draws its own
        window.level = .popUpMenu
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.onClose = { [weak self] in self?.close() }
        window.alphaValue = 0
        window.makeKeyAndOrderFront(nil)
        window.animator().alphaValue = 1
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

/// The system switch turns gray whenever another app is in front, which for a menu bar
/// panel is always.
private struct PanelSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            Capsule()
                .fill(configuration.isOn ? AnyShapeStyle(Brand.flame) : AnyShapeStyle(.primary.opacity(0.18)))
                .frame(width: 38, height: 22)
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle().fill(.white).shadow(color: .black.opacity(0.25), radius: 1.5, y: 1).padding(2)
                }
                .animation(.spring(duration: 0.22), value: configuration.isOn)
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

struct PanelView: View {
    private static let drawerTime = 0.22
    private static let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)

    @ObservedObject var agent: Agent
    let changeKey: () -> Void
    let fixPermissions: () -> Void
    let connect: () -> Void
    let type: () -> Void
    let openTasks: () -> Void
    let openBoard: () -> Void
    let setHomeThread: () -> Void
    let switchEngine: () -> Void

    @State private var speaks = Settings.voiceOutput
    @State private var voice = Settings.voice
    @State private var showsVoices = false
    @State private var wakeWord = Settings.wakeWord
    @State private var volume = Double(Settings.voiceVolume)
    @Namespace private var modeSpace
    @State private var sideBySide = Settings.sideBySide
    @State private var screenGlow = Settings.screenGlow
    @State private var sounds = Settings.sounds
    @State private var toasts = Settings.toasts
    @State private var whisper = Settings.whisperAtNight
    @State private var personality = Settings.personality
    @State private var paused = Pause.isOn
    @ObservedObject private var savings = Savings.shared
    @ObservedObject private var rhythm = Rhythm.shared
    @ObservedObject private var tasks = JarvisTasks.shared
    @ObservedObject private var memory = ActivityMemory.shared
    private enum Tab { case home, settings }
    @State private var tab = Tab.home
    @Namespace private var tabSpace
    @Environment(\.colorScheme) private var colorScheme
    @State private var openAtLogin = LoginItem.isOn
    private let wakeDenied = WakeListener.isDenied
    private let missingPermissions = Permissions.missingCount
    private let hasKey = Settings.apiKey != nil

    var body: some View {
        VStack(spacing: 10) {
            header
            tabBar
            if tab == .home {
                if paused { pausedBanner }
                modePicker
                HStack(spacing: 6) {
                    let dictating = agent.isTranscribing && !agent.inMeeting
                    quickButton(dictating ? "Stop" : "Transcribe", dictating ? "stop.circle.fill" : "waveform.badge.mic",
                                hint: "⌥⇧D", active: dictating) { agent.toggleTranscribing() }
                    quickButton(agent.inMeeting ? "End" : "Meeting", agent.inMeeting ? "stop.circle.fill" : "person.2.wave.2",
                                hint: "⌥⇧M", active: agent.inMeeting) { agent.toggleMeeting() }
                    quickButton("Tasks", "checklist", hint: "⌥⇧T", active: false, action: openTasks)
                    quickButton("Board", "rectangle.3.group", hint: "⌥⇧B", active: false, action: openBoard)
                }
                card {
                    link("flame.fill", "Back office", backOffice.value, tint: Brand.flame, warn: backOffice.warn, action: setHomeThread)
                    if let reply = agent.lastJarvisReply {
                        divider
                        Text(reply.text)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 8)
                            .textSelection(.enabled)
                    }
                }
                card { toolsCard }
                if !Daily.shared.favorites.isEmpty || !recent.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Daily.shared.favorites.map { ($0, true) } + recent.map { ($0, false) }, id: \.0) { title, pinned in
                                Button { agent.ask(title) } label: {
                                    Label(title, systemImage: pinned ? "pin.fill" : "arrow.clockwise")
                                        .font(.system(size: 11))
                                        .lineLimit(1)
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 5)
                                        .background(Capsule().fill(.primary.opacity(0.08)))
                                }
                                .buttonStyle(.plain)
                                .help("Do it again")
                            }
                        }
                    }
                }
                if savings.week() >= 60 {
                    HStack(spacing: 6) {
                        Image(systemName: "hourglass").foregroundStyle(Brand.flame)
                        Text("Saved you about \(Savings.format(savings.week())) this week")
                        Spacer(minLength: 0)
                        if rhythm.streak() > 0 {
                            Label("\(rhythm.streak())-day focus streak", systemImage: "flame.fill").foregroundStyle(Brand.flame)
                        }
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                }
            } else {
                card {
                    row("bubble.left.fill", "Replies", nil, tint: Brand.flame, on: true) { replyPicker }
                    if speaks {
                        volumeRow
                        if Settings.engine == .gemini { voiceDrawer }
                    }
                    divider
                    row("waveform", "“Hey \(WakeListener.name)”", wakeDetail, tint: .green, on: wakeWord && !wakeDenied) {
                        Toggle("Wake word", isOn: $wakeWord)
                    }
                    .geometryGroup() // moves as one piece while the drawer opens
                }
                card {
                    row("speaker.wave.2.fill", "Sounds", "Chimes for wake, done, failed and each click", tint: .pink, on: sounds) {
                        Toggle("Sounds", isOn: $sounds)
                    }
                    divider
                    row("moon.fill", "Whisper at night", "Softer and shorter from 10 PM to 7 AM", tint: .indigo, on: whisper) {
                        Toggle("Whisper at night", isOn: $whisper)
                    }
                    divider
                    row("rectangle.stack.fill", "Edge cards", "A small card when a background job finishes", tint: .blue, on: toasts) {
                        Toggle("Edge cards", isOn: $toasts)
                    }
                    divider
                    row("gauge.with.dots.needle.33percent", "HUD", "Time, timers, streak and to-dos at the top left", tint: .mint, on: rhythm.hud) {
                        Toggle("HUD", isOn: $rhythm.hud)
                    }
                    divider
                    row("person.wave.2.fill", "Personality", "How much Jarvis says", tint: Brand.gold, on: true) {
                        Picker("Personality", selection: $personality) {
                            ForEach(Personality.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 150)
                    }
                }
                card {
                    row("rectangle.split.2x1.fill", "Side by side", "Works in the background, leaves you the mouse", tint: .teal, on: sideBySide) {
                        Toggle("Side by side", isOn: $sideBySide)
                    }
                    divider
                    row("sparkles.rectangle.stack.fill", "Screen glow", "Edges glow in the mode's color; ideas fly onto the screen", tint: .orange, on: screenGlow) {
                        Toggle("Screen glow", isOn: $screenGlow)
                    }
                    divider
                    row("brain.fill", "Remember my day", "App and window titles. Stored on this Mac; recent ones go with your requests", tint: .purple, on: memory.enabled) {
                        Toggle("Remember my day", isOn: $memory.enabled)
                    }
                    if let warning = memory.warning {
                        Label(warning, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                    }
                    Button("Erase what Jarvis remembered") { memory.forget() }
                        .buttonStyle(.plain)
                        .font(.system(size: 11))
                        .foregroundStyle(.red.opacity(0.85))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.horizontal, 11)
                        .padding(.bottom, 8)
                }
                card {
                    link("brain.head.profile", "Brain", Settings.engine.name, tint: Brand.gold, warn: false, action: switchEngine)
                    divider
                    link("key.fill", "\(Settings.engine.name) API key", hasKey ? "Change" : "Add", tint: Brand.ember, warn: !hasKey, action: changeKey)
                    divider
                    row("power", "Open at login", "Start Jarvis when you sign in", tint: .green, on: openAtLogin) {
                        Toggle("Open at login", isOn: $openAtLogin)
                    }
                    if missingPermissions > 0 {
                        divider
                        link("lock.shield.fill", "Permissions", "\(missingPermissions) missing", tint: .red, warn: true, action: fixPermissions)
                    }
                }
            }
            footer
        }
        .toggleStyle(PanelSwitch())
        .controlSize(.small)
        .labelsHidden()
        .padding(12)
        .frame(width: 304)
        .background(Glass(cornerRadius: 24))
        .background {
            // Only the part outside the panel, or it would show through the glass.
            Self.shape.fill(.black)
                .shadow(color: .black.opacity(0.28), radius: 11, y: 5)
                .mask(Rectangle().padding(-40).overlay(Self.shape.blendMode(.destinationOut)).compositingGroup())
        }
        .onChange(of: speaks) { Settings.voiceOutput = speaks; agent.voiceOutputChanged() }
        .onChange(of: voice) { Settings.voice = voice; agent.voiceChanged() }
        .onChange(of: volume) { Settings.voiceVolume = Float(volume) }
        .onChange(of: sideBySide) { Settings.sideBySide = sideBySide }
        .onChange(of: sounds) { Settings.sounds = sounds }
        .onChange(of: toasts) { Settings.toasts = toasts }
        .onChange(of: whisper) { Settings.whisperAtNight = whisper }
        .onChange(of: personality) { Settings.personality = personality }
        .onReceive(NotificationCenter.default.publisher(for: Pause.changed)) { _ in paused = Pause.isOn }
        .onChange(of: screenGlow) {
            Settings.screenGlow = screenGlow
            if !screenGlow { ScreenFX.shared.aura(nil, working: false); ScreenFX.shared.clearIdeas() }
        }
        .onChange(of: openAtLogin) {
            // Flipping back below lands here again, and must not undo what was just asked for.
            guard openAtLogin != LoginItem.isOn else { return }
            LoginItem.set(openAtLogin)
            openAtLogin = LoginItem.isOn
        }
        .onChange(of: wakeWord) {
            Settings.wakeWord = wakeWord
            if wakeWord, wakeDenied { Permissions.openSettings("Privacy_SpeechRecognition") }
            agent.wakeWordChanged()
        }
    }

    private var header: some View {
        HStack(spacing: 11) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 42, height: 42)
            VStack(alignment: .leading, spacing: 2) {
                Text("Jarvis").font(.system(size: 15, weight: .semibold))
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Circle().fill(status.color).frame(width: 7, height: 7)
                    Text(status.text).font(.system(size: 12)).foregroundStyle(.secondary)
                        .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            callButton
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)
    }

    /// Home for what you do, Settings for how Jarvis behaves; one sliding pill between them.
    private var tabBar: some View {
        HStack(spacing: 2) {
            tabButton("Home", "house.fill", .home)
            tabButton("Settings", "slider.horizontal.3", .settings)
        }
        .padding(3)
        .background(Capsule().fill(.primary.opacity(0.06)))
    }

    private func tabButton(_ title: String, _ icon: String, _ value: Tab) -> some View {
        let on = tab == value
        return Button { withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { tab = value } } label: {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 10, weight: .semibold))
                Text(title).font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(on ? .primary : .secondary)
            .frame(maxWidth: .infinity)
            .frame(height: 24)
            .background {
                if on {
                    // Lighter than its track in both looks, so it reads as raised.
                    Capsule().fill(colorScheme == .dark ? .white.opacity(0.16) : .white)
                        .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
                        .matchedGeometryEffect(id: "tab", in: tabSpace)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var backOffice: (value: String, warn: Bool) {
        guard JarvisLink.isConnected else { return ("Connect", true) }
        return (agent.jarvisJobs > 0 ? "Working on \(agent.jarvisJobs)" : "Connected", false)
    }

    private var status: (text: String, color: Color) {
        if !hasKey { return ("Add your \(Settings.engine.name) key", .orange) }
        switch agent.phase {
        case .off: return (missingPermissions > 0 ? "Needs permissions" : "Disconnected", .orange)
        case .disconnected: return (wakeWord && !wakeDenied ? "Say “Hey \(WakeListener.name)” or tap ⌥⇧J" : "Off · tap ⌥⇧J to turn on", .gray)
        case .connecting: return ("Connecting…", .orange)
        case .ready: return (agent.quiet ? "Connected, mic off" : "Connected", .green)
        case .failed(let message): return (message, .red)
        }
    }

    private var callButton: some View {
        let onCall = agent.phase == .ready || agent.phase == .connecting
        return Button { onCall ? agent.hangUp() : connect() } label: {
            Text(onCall ? "Disconnect" : "Connect")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(onCall ? Color.red : .white)
                .fixedSize()
                .padding(.horizontal, 12)
                .frame(height: 26)
                .background(Capsule().fill(onCall ? AnyShapeStyle(.primary.opacity(0.08)) : AnyShapeStyle(Brand.flame)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Hotkey: tap ⌥⇧J to turn Jarvis on or off, hold it to talk")
    }

    private var wakeDetail: String {
        wakeWord && wakeDenied ? "Allow Speech Recognition" : "Keeps the mic on"
    }

    // MARK: Replies

    /// Both choices are named, so nobody has to guess what "off" means.
    private var replyPicker: some View {
        HStack(spacing: 0) {
            segment("Voice", value: true)
            segment("Text", value: false)
        }
        .padding(2)
        .background(Capsule().fill(.primary.opacity(0.09)))
    }

    private func segment(_ title: String, value: Bool) -> some View {
        let selected = speaks == value
        return Button { withAnimation(.easeOut(duration: Self.drawerTime)) { speaks = value } } label: {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(selected ? .white : .secondary)
                .frame(width: 50, height: 22)
                .background(Capsule().fill(selected ? AnyShapeStyle(Brand.flame) : AnyShapeStyle(.clear)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func quickButton(_ title: String, _ icon: String, hint: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            // Icon on top: four of these share the row, and a label beside its icon breaks mid-word.
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 13, weight: .medium)).frame(height: 16)
                Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
                Text(hint).font(.system(size: 9)).foregroundStyle(.tertiary)
            }
            .foregroundStyle(active ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(active ? AnyShapeStyle(Color.red.gradient) : AnyShapeStyle(.primary.opacity(0.06))))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.15), value: active)
    }

    // MARK: Mode

    private var modePicker: some View {
        HStack(spacing: 4) {
            Button { withAnimation(.spring(duration: 0.3)) { agent.setAutoRoute(true) } } label: {
                HStack(spacing: 5) {
                    Image(systemName: "wand.and.stars").font(.system(size: 11, weight: .semibold))
                    if agent.autoRoute { Text("Auto").font(.system(size: 12, weight: .medium)).fixedSize() }
                }
                .foregroundStyle(agent.autoRoute ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                .frame(maxWidth: .infinity, minHeight: 28)
                .background {
                    if agent.autoRoute {
                        Capsule().fill(Brand.gradient)
                            .shadow(color: Brand.flame.opacity(0.45), radius: 5, y: 2)
                            .matchedGeometryEffect(id: "mode", in: modeSpace)
                    }
                }
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Jarvis picks Work, Plan or Assist from what you say")
            ForEach(Mode.allCases, id: \.self) { option in
                let picked = !agent.autoRoute && agent.mode == option
                let routed = agent.autoRoute && agent.mode == option
                Button { withAnimation(.spring(duration: 0.3)) { agent.pickMode(option) } } label: {
                    HStack(spacing: 5) {
                        Image(systemName: option.icon).font(.system(size: 11, weight: .semibold))
                        // Five modes don't fit with names; only the active one shows its name.
                        if picked || routed { Text(option.title).font(.system(size: 12, weight: .medium)).fixedSize() }
                    }
                    .foregroundStyle(picked ? AnyShapeStyle(.white) : routed ? AnyShapeStyle(Brand.flame) : AnyShapeStyle(.secondary))
                    .overlay(alignment: .bottom) {
                        // Where Auto has put Jarvis right now.
                        if routed { Circle().fill(Brand.flame).frame(width: 4, height: 4).offset(y: 6) }
                    }
                    .frame(maxWidth: .infinity, minHeight: 28)
                    .background {
                        if picked {
                            Capsule().fill(Brand.gradient)
                                .shadow(color: Brand.flame.opacity(0.45), radius: 5, y: 2)
                                .matchedGeometryEffect(id: "mode", in: modeSpace)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(option.help)
            }
        }
        .padding(3)
        .background(Capsule().fill(.primary.opacity(0.06)))
    }

    // MARK: Tools

    private var toolsDetail: String {
        if agent.checkingTools && agent.tools == nil { return "Checking…" }
        if let problem = agent.toolsProblem, agent.tools == nil { return problem }
        guard let tools = agent.tools else { return "Tap to check" }
        let connected = tools.filter { $0.state == .connected }.count
        let needs = tools.filter { $0.state == .needsAuth }.count
        return needs > 0 ? "\(connected) connected, \(needs) need sign in" : "\(connected) connected"
    }

    private var toolsCard: some View {
        VStack(spacing: 0) {
            Button { agent.refreshTools() } label: {
                row("square.grid.2x2.fill", "Your tools", toolsDetail, tint: .blue, on: true) {
                    if agent.checkingTools {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let tools = agent.tools, !tools.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 5)], alignment: .leading, spacing: 5) {
                    ForEach(tools) { tool in ToolChip(tool: tool) }
                }
                .padding(.horizontal, 11)
                .padding(.bottom, 10)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.easeOut(duration: 0.2), value: agent.tools)
        .onAppear { if agent.tools == nil { agent.refreshTools() } }
    }

    private var volumeRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "speaker.fill").font(.system(size: 10)).foregroundStyle(.secondary)
            Slider(value: $volume, in: 0.05...1) { Text("Volume") }
                .tint(Brand.flame)
            Image(systemName: "speaker.wave.3.fill").font(.system(size: 10)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 13)
        .padding(.bottom, 6)
    }

    private var voiceDrawer: some View {
        VStack(spacing: 0) {
            DrawerRow { withAnimation(.easeOut(duration: Self.drawerTime)) { showsVoices.toggle() } } label: {
                Text("Voice")
                Spacer()
                Text(voice.title).foregroundStyle(.secondary)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(showsVoices ? 90 : 0))
            }
            VStack(spacing: 0) {
                ForEach(Voice.allCases, id: \.self) { option in
                    DrawerRow { voice = option } label: {
                        Text(option.title)
                        Text(option.character).font(.system(size: 11)).foregroundStyle(.secondary)
                        Spacer()
                        if option == voice {
                            Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Brand.flame)
                        }
                    }
                    .accessibilityAddTraits(option == voice ? .isSelected : [])
                }
            }
            .frame(height: showsVoices ? nil : 0, alignment: .top)
            .clipped()
            .opacity(showsVoices ? 1 : 0)
            .allowsHitTesting(showsVoices)
            .accessibilityHidden(!showsVoices)
        }
        .padding(.bottom, 6)
    }

    private var footer: some View {
        HStack(spacing: 5) {
            keyCap("esc")
            Text("stops").font(.system(size: 11)).padding(.trailing, 6)
            Button(action: type) {
                HStack(spacing: 5) {
                    keyCap(HotKey.label)
                    Text("types").font(.system(size: 11))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Type to \(WakeListener.name) instead of talking")
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }.buttonStyle(.plain).font(.system(size: 12, weight: .medium)).keyboardShortcut("q")
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
        .padding(.bottom, 1)
    }

    private func keyCap(_ key: String) -> some View {
        Text(key).font(.system(size: 10, weight: .semibold)).padding(.horizontal, 5).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4).fill(.primary.opacity(0.09)))
    }

    // MARK: Pieces

    private var cardShape: RoundedRectangle { RoundedRectangle(cornerRadius: 14, style: .continuous) }
    /// The last few things he asked for, newest first, to run again in one click.
    private var recent: [String] {
        var seen = Set<String>()
        return tasks.items
            .filter { ($0.kind == .voice || $0.kind == .typed) && $0.state == .done && $0.title.count > 3 && $0.title.count < 80 }
            .map(\.title)
            .filter { seen.insert($0.lowercased()).inserted && !Daily.shared.favorites.contains($0) }
            .prefix(3)
            .map { $0 }
    }

    /// The kill switch is on: say so first, with the way back.
    private var pausedBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "stop.circle.fill").foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 1) {
                Text("Jarvis is stopped").font(.system(size: 12, weight: .semibold))
                Text("Phone tasks are turned away on this Mac").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button("Resume") { Pause.set(false) }
                .buttonStyle(.borderedProminent)
                .tint(Brand.flame)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.red.opacity(0.12)))
    }

    private var divider: some View { Divider().opacity(0.6).padding(.leading, 49) }

    private func card<V: View>(@ViewBuilder _ content: () -> V) -> some View {
        VStack(spacing: 0, content: content).background(cardShape.fill(.primary.opacity(0.055)))
    }

    private func row<V: View>(_ icon: String, _ title: String, _ detail: String?, tint: Color, on: Bool, @ViewBuilder _ control: () -> V) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(on ? .white : .secondary)
                .frame(width: 28, height: 28)
                .background(Circle().fill(on ? AnyShapeStyle(tint.gradient) : AnyShapeStyle(.primary.opacity(0.1))))
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.system(size: 13, weight: .medium))
                if let detail { Text(detail).font(.system(size: 11)).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 4)
            control()
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
    }

    private func link(_ icon: String, _ title: String, _ value: String, tint: Color, warn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            row(icon, title, nil, tint: tint, on: true) {
                HStack(spacing: 4) {
                    Text(value).font(.system(size: 12)).foregroundStyle(warn ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A line inside a card, level with the row titles, that lights up under the pointer.
private struct DrawerRow<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: Label
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) { label }
                .font(.system(size: 13))
                .padding(.horizontal, 7)
                .frame(maxWidth: .infinity, minHeight: 26)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.primary.opacity(hovered ? 0.08 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.leading, 42)
        .padding(.trailing, 4)
        .onHover { hovered = $0 }
    }
}

/// One of the user's tools, with a dot for whether the back office can reach it.
private struct ToolChip: View {
    let tool: Tools.Server

    private var color: Color {
        switch tool.state {
        case .connected: return .green
        case .needsAuth: return .orange
        case .failed: return .red
        case .unknown: return .gray
        }
    }

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
                .shadow(color: color.opacity(0.7), radius: tool.state == .connected ? 2.5 : 0)
            Text(tool.title).font(.system(size: 11, weight: .medium)).lineLimit(1).truncationMode(.tail)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
        .background(Capsule().fill(.primary.opacity(0.07)))
        .help(tool.state == .needsAuth ? "\(tool.title) needs signing in" : tool.state == .failed ? "\(tool.title) isn't working" : tool.title)
    }
}
