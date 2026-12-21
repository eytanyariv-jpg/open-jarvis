import AppKit
import Carbon.HIToolbox
import Combine

@main
enum Main {
    @MainActor static func main() {
        // For the weekly self review: prints the improvement log, decrypted, and exits.
        if let flag = CommandLine.arguments.firstIndex(of: "--board-preview") {
            let options = Array(CommandLine.arguments.dropFirst(flag + 1))
            let path = options.first ?? "board.png"
            do { try BoardWindow.renderPreview(to: path, scene: options.dropFirst().first ?? "flow"); print(path) } catch { print(error.localizedDescription) }
            return
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--export-log") {
            let days = CommandLine.arguments.dropFirst(flag + 1).first.flatMap { Int($0) } ?? 7
            ImprovementLog.export(days: days).forEach { print($0) }
            return
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--dump-request") {
            // The exact system prompt and tools for a mode, for the reply evals (ops/jarvis-evals).
            let name = CommandLine.arguments.dropFirst(flag + 1).first ?? Settings.mode.rawValue
            let mode = Mode.allCases.first { $0.rawValue == name || $0.routeName == name } ?? Settings.mode
            var body = ClaudeClient.body(messages: [], mode: mode)
            body["jarvis_mode"] = mode.rawValue
            if let data = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]) { print(String(decoding: data, as: UTF8.self)) }
            return
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--fx-preview") {
            // Shows the screen effects for a visual check without starting a call; quits by itself.
            let seconds = CommandLine.arguments.dropFirst(flag + 1).first.flatMap { Double($0) } ?? 8
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            Task { @MainActor in
                let fx = ScreenFX.shared
                fx.aura(.assist, working: false)
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                fx.aura(.brainstorm, working: true)
                fx.burst(center: "Growth ideas", ideas: ["Founder videos", "Case study page", "New niche", "Referral bonus", "Podcast guests", "Free audit"], add: false)
                try? await Task.sleep(nanoseconds: UInt64(seconds * 0.5e9))
                fx.burst(center: nil, ideas: ["Texas detailers first", "Before and after clips", "Partner with a local supply store"], add: true)
                try? await Task.sleep(nanoseconds: UInt64(seconds * 0.5e9))
                app.terminate(nil)
            }
            app.run()
            return
        }
        let delegate = AppDelegate()
        let app = NSApplication.shared
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let agent = Agent()
    private let setup = SetupWindow()
    private let panel = MenuPanel()
    private let bar = CommandBar()
    private var hotKey: HotKey?
    private var tasksKey: HotKey?
    private var transcribeKey: HotKey?
    private var boardKey: HotKey?
    private let board = BoardWindow()
    private let sheet = TaskSheet()
    private let meetingWindow = MeetingWindow()
    private var statusItem: NSStatusItem?
    private var phaseWatcher: AnyCancellable?
    private var talkKey: HotKey?
    private var meetingKey: HotKey?
    private var localServer: LocalServer?
    private var pauseWatcher: NSObjectProtocol?
    private var services: ServicesProvider?
    private lazy var pill = SidePill(agent: agent)
    private var pillKey: HotKey?
    private lazy var dashboard = DashboardWindow(agent: agent)
    private var dashboardKey: HotKey?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Settings.registerDefaults()
        // Calls and texts to the Jarvis line reach this Mac through the relay. First, so a cold start answers fast.
        if let token = LocalServer.token() {
            localServer = LocalServer(token: token, isBusy: { [weak self] in self?.agent.isBusyWithUser ?? true }) { [weak self] task, source, done in
                guard let self else { return done(nil) }
                self.agent.runRemote(task, source: source, done: done)
            }
            localServer?.start()
        }

        NSApp.mainMenu = Self.editMenu()

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = Self.menuBarIcon()
        item.button?.target = self
        item.button?.action = #selector(togglePanel)
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        statusItem = item

        // Dimmed while no call is up.
        phaseWatcher = agent.$phase.removeDuplicates().sink { [weak item, weak self] phase in
            item?.button?.appearsDisabled = phase != .ready
            // Only for his own calls, not silent tasks from the phone.
            guard phase == .ready, let window = item?.button?.window else { return }
            // @Published reports before the value lands, so look a moment later.
            Task { @MainActor in
                guard self?.agent.isBusyWithUser == true else { return }
                Immersion.shared.wake(from: CGPoint(x: window.frame.midX, y: window.frame.midY))
            }
        }

        hotKey = HotKey { [weak self] in MainActor.assumeIsolated { self?.toggleBar() } }
        tasksKey = HotKey(key: kVK_ANSI_T, id: 2) { [weak self] in MainActor.assumeIsolated { self?.toggleTasks() } }
        transcribeKey = HotKey(key: kVK_ANSI_D, id: 3) { [weak self] in MainActor.assumeIsolated { self?.agent.toggleTranscribing() } }
        boardKey = HotKey(key: kVK_ANSI_B, id: 4) { [weak self] in MainActor.assumeIsolated { self?.board.toggle() } }
        talkKey = HotKey(key: kVK_ANSI_J, id: 5, release: { [weak self] in MainActor.assumeIsolated { self?.agent.holdToTalk(false) } }) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard self.agent.isOnCall || (Settings.apiKey != nil && Permissions.allGranted) else {
                    self.begin(calling: true)
                    return
                }
                self.agent.holdToTalk(true)
            }
        }
        meetingKey = HotKey(key: kVK_ANSI_M, id: 6) { [weak self] in MainActor.assumeIsolated { self?.agent.toggleMeeting() } }
        Board.shared.onShow = { [weak self] in self?.board.show() }
        pillKey = HotKey(key: kVK_ANSI_P, id: 7) { [weak self] in MainActor.assumeIsolated { self?.pill.toggle() } }
        pill.start(actions: .init(openBoard: { [weak self] in self?.board.toggle() },
                                  openTasks: { [weak self] in self?.toggleTasks() },
                                  openPanel: { [weak self] in self?.togglePanel() },
                                  openDashboard: { [weak self] origin in self?.dashboard.toggle(from: origin) }))
        dashboard.openBoard = { [weak self] in self?.board.toggle() }
        dashboardKey = HotKey(key: kVK_ANSI_H, id: 8) { [weak self] in MainActor.assumeIsolated { self?.dashboard.toggle() } }
        MeetingSession.shared.onShow = { [weak self] in self?.meetingWindow.show() }
        MeetingSession.shared.onHide = { [weak self] in self?.meetingWindow.hide() }
        Board.shared.onResize = { [weak self] factor, side in self?.board.resize(by: factor, side: side) }
        DailyRecapTimer.shared.start()
        Rhythm.shared.start()
        Daily.shared.start()
        services = ServicesProvider { [weak self] text in self?.agent.ask(text) }
        NSApp.servicesProvider = services
        NSUpdateDynamicServices()
        // The kill switch: the reply ("Stopped.") gets a moment, then the call ends.
        pauseWatcher = NotificationCenter.default.addObserver(forName: Pause.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard Pause.isOn else { return Toasts.shared.show("Jarvis resumed", icon: "play.circle.fill") }
                Toasts.shared.show("Everything stopped", detail: "Say \"resume everything\" or use the panel to undo.", icon: "stop.circle.fill", tint: .red)
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    if self?.agent.isOnCall == true { self?.agent.hangUp() }
                }
            }
        }
        agent.onKeyRejected = { [weak self] reason in self?.askForKey(error: reason) }
        // An open text box has the keyboard and would get what Jarvis types.
        agent.onTask = { [weak self] in self?.bar.close() }
        agent.idle()
    }

    /// Reopening from Finder should not start a call or prompt for permissions.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows && !panel.isOpen { togglePanel() }
        return false
    }

    func applicationWillTerminate(_ notification: Notification) { agent.stop() }

    /// Only an explicit request to talk can start a voice session.
    private func begin(calling: Bool = false) {
        guard Settings.apiKey != nil else { return askForKey() }
        guard Permissions.allGranted else { return askForPermissions() }
        setup.close()
        if calling { agent.start(announce: true) } else { agent.idle() }
    }

    private func askForKey(error: String? = nil) {
        bar.close()
        setup.show(APIKeyView(initialError: error) { [weak self] in self?.begin() })
    }

    private func askForPermissions() {
        setup.show(PermissionsView { [weak self] in self?.begin() })
    }

    static func relaunch() {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    // MARK: Task sheet

    private func toggleTasks() {
        panel.close()
        sheet.toggle(agent: agent) { [weak self] text in self?.agent.ask(text) }
    }

    // MARK: Text box

    private func toggleBar() {
        guard !bar.isOpen else { return bar.close() }
        guard Settings.apiKey != nil, Permissions.allGranted else { return begin() }
        panel.close()
        agent.pauseForTyping()
        bar.open(CommandBarView(agent: agent, connect: { [weak self] in self?.agent.start() }, submit: { [weak self] text in
            // Closed first, so the keyboard is back with the front app before anything is typed there.
            self?.bar.close()
            self?.agent.ask(text)
        }, toggleMic: { [weak self] in
            guard let self else { return }
            self.agent.setQuiet(!self.agent.quiet)
        }, close: { [weak self] in self?.bar.close() }))
    }

    // MARK: Menu bar

    @objc private func togglePanel() {
        guard !panel.isOpen, let button = statusItem?.button else { return panel.close() }
        bar.close()
        func closing(_ action: @escaping () -> Void) -> () -> Void {
            { [weak self] in self?.panel.close(); action() }
        }
        panel.open(PanelView(agent: agent,
                             changeKey: closing { [weak self] in self?.askForKey() },
                             fixPermissions: closing { [weak self] in self?.askForPermissions() },
                             connect: { [weak self] in
                                 // Setup opens its own window; the panel would sit on top of it.
                                 if Settings.apiKey == nil || !Permissions.allGranted { self?.panel.close() }
                                 self?.begin(calling: true)
                             },
                             type: { [weak self] in self?.toggleBar() },
                             openTasks: closing { [weak self] in self?.toggleTasks() },
                             openBoard: closing { [weak self] in self?.board.toggle() },
                             setHomeThread: closing { JarvisLink.askForHomeThread() },
                             switchEngine: closing { [weak self] in
                                 Settings.engine = Settings.engine == .claude ? .gemini : .claude
                                 self?.agent.stop()
                                 self?.begin()
                             }),
                   below: button)
    }

    /// The flame with a hollow core, as a template so macOS tints it.
    static func menuBarIcon() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let area = CGRect(x: 3.5, y: 1.5, width: 11, height: 15)
            context.addPath(FlameShape().path(in: area).cgPath)
            context.addPath(FlameCoreShape().path(in: area).cgPath)
            context.fillPath(using: .evenOdd)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Jarvis"
        return image
    }

    /// Never visible, but without it Cmd+V does nothing in the key field.
    private static func editMenu() -> NSMenu {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let main = NSMenu()
        main.addItem(NSMenuItem())
        let holder = NSMenuItem()
        holder.submenu = edit
        main.addItem(holder)
        return main
    }
}
