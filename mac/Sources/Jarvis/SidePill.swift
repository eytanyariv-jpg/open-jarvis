import AppKit
import Combine
import SwiftUI

/// The pill that always sits on the right edge of the screen, like Notion Calendar's meeting pill:
/// the power button turns on Jarvis mode (a call, with the pointer following the mouse), the
/// three dots pick a mode, and the card shows the next meeting with its join link, docs and a
/// prep box. Left out of screen sharing, takes no focus until you type in it.
@MainActor
final class SidePill {
    struct Actions {
        let openBoard: () -> Void
        let openTasks: () -> Void
        let openPanel: () -> Void
        /// Gets where the pill is, so the dashboard can grow out of it.
        var openDashboard: (CGRect?) -> Void = { _ in }
    }

    private final class Window: NSPanel {
        override var canBecomeKey: Bool { true }
        override func cancelOperation(_ sender: Any?) { model?.expanded = false }
        weak var model: PillModel?
    }

    private let agent: Agent
    private let model = PillModel()
    private var window: Window?
    private var watchers: Set<AnyCancellable> = []
    private var screenWatcher: Any?
    private var hiddenTask: Task<Void, Never>?
    /// Where the mouse and the pill were when a drag began, so the pill follows by the same
    /// amount instead of snapping its middle to the pointer.
    private var dragFrom: (mouse: CGFloat, height: CGFloat)?

    nonisolated static let railWidth: CGFloat = 44
    nonisolated static let cardWidth: CGFloat = 300
    nonisolated static let gap: CGFloat = 8
    /// The small card shown while the mouse rests on the rail.
    nonisolated static let peekWidth: CGFloat = 210

    init(agent: Agent) { self.agent = agent }

    static var isOn: Bool {
        get { UserDefaults.standard.object(forKey: "sidePill") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "sidePill") }
    }

    /// Where the rail's middle sits on the right edge, 0 at the bottom to 1 at the top. Dragging the flame moves it.
    private static var height: CGFloat {
        get { (UserDefaults.standard.object(forKey: "sidePillY") as? NSNumber).map { CGFloat($0.doubleValue) } ?? 0.62 }
        set { UserDefaults.standard.set(Double(max(0.05, min(0.95, newValue))), forKey: "sidePillY") }
    }

    func start(actions: Actions) {
        let calendar = CalendarWatch.shared
        calendar.start()
        model.hide = { [weak self] hours in self?.hide(hours: hours) }
        model.moved = { [weak self] y in self?.move(to: y) }
        model.dropped = { [weak self] in self?.dragFrom = nil }
        let view = SidePillView(model: model, agent: agent, calendar: calendar, actions: actions)
        let host = NSHostingView(rootView: AnyView(view))
        host.sizingOptions = []
        let window = Window(contentRect: CGRect(x: 0, y: 0, width: Self.railWidth, height: 160),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.model = model
        window.contentView = host
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        // Buttons (mic, power) leave the keyboard with the app in front, so dictation lands
        // in his field; only the text boxes take it.
        window.becomesKeyOnlyIfNeeded = true
        window.level = .floating
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        // The people on a shared screen never see it.
        window.sharingType = .none
        self.window = window

        // Opening or closing the card resizes at once; the measured height follows below.
        model.$expanded.removeDuplicates().dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.layout() } }
            .store(in: &watchers)
        model.$peeking.removeDuplicates().dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.layout() } }
            .store(in: &watchers)
        // Size follows the content: rail alone, or rail plus card.
        model.objectWillChange
            .merge(with: calendar.objectWillChange, agent.objectWillChange)
            .debounce(for: .milliseconds(30), scheduler: RunLoop.main)
            .sink { [weak self] in self?.layout() }
            .store(in: &watchers)
        // A meeting about to start opens the card by itself, once per meeting.
        calendar.$now.combineLatest(calendar.$events, calendar.$frontApp, agent.$inMeeting)
            .sink { [weak self] now, events, app, inMeeting in
                guard let self else { return }
                let pick = PillSuggestion.pick(events: events, now: now, frontApp: app, inMeeting: inMeeting, dismissed: self.model.dismissed)
                guard pick != self.model.suggestion else { return }
                self.model.suggestion = pick
                if let pick, pick.event != nil, !self.model.opened.contains(pick.key) {
                    self.model.opened.insert(pick.key)
                    self.model.selected = pick.event
                    self.model.expanded = true
                    if self.window?.isVisible == true { NSSound(named: "Tink")?.play() }
                }
            }
            .store(in: &watchers)
        screenWatcher = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.layout() }
        }
        if Self.isOn { show() }
    }

    func toggle() {
        if window?.isVisible == true {
            Self.isOn = false
            window?.orderOut(nil)
        } else {
            Self.isOn = true
            hiddenTask?.cancel()
            show()
        }
    }

    private func show() {
        layout()
        window?.orderFrontRegardless()
    }

    private func hide(hours: Double) {
        model.expanded = false
        window?.orderOut(nil)
        hiddenTask?.cancel()
        hiddenTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(hours * 3600e9))
            guard !Task.isCancelled, Self.isOn else { return }
            self?.show()
        }
    }

    private static var screen: NSScreen? { NSScreen.screens.first }

    /// The rail's top stays put whatever the card does: content is top-aligned, so the window
    /// grows downward from there. Centering the whole window made the rail jump up when the
    /// taller card opened.
    nonisolated static func frame(area: CGRect, expanded: Bool, contentHeight: CGFloat, railHeight: CGFloat, position: CGFloat, peeking: Bool = false) -> CGRect {
        let width = expanded ? railWidth + gap + cardWidth : peeking ? railWidth + gap + peekWidth : railWidth
        let height = min(max(contentHeight, railHeight), area.height - 20)
        let railTop = area.minY + area.height * position + railHeight / 2
        let top = min(max(railTop, area.minY + 10 + height), area.maxY - 10)
        return CGRect(x: area.maxX - width, y: top - height, width: width, height: height).integral
    }

    private func layout() {
        guard let window, let area = Self.screen?.visibleFrame else { return }
        // Until the card has been measured, its height is a guess; the rail alone is known.
        let peeking = model.peeking && !model.expanded
        let content = model.expanded || peeking ? model.contentHeight : model.railHeight
        let frame = Self.frame(area: area, expanded: model.expanded, contentHeight: content, railHeight: model.railHeight, position: Self.height, peeking: peeking)
        if window.frame != frame { window.setFrame(frame, display: true, animate: false) }
        model.windowFrame = frame
        // Closing the card hands the keyboard back to the app in front.
        if !model.expanded, window.isKeyWindow, window.isVisible {
            window.orderOut(nil)
            window.orderFrontRegardless()
        }
    }

    private func move(to mouseY: CGFloat) {
        guard let area = Self.screen?.visibleFrame, area.height > 0 else { return }
        let from = dragFrom ?? (mouseY, Self.height)
        dragFrom = from
        Self.height = from.height + (mouseY - from.mouse) / area.height
        layout()
    }
}

@MainActor
final class PillModel: ObservableObject {
    @Published var expanded = false { didSet { if expanded { peeking = false } } }
    /// The mouse has rested on the rail: a small card shows the next meeting and what Jarvis is doing.
    @Published var peeking = false
    /// Measured by the view: a hosting view with no sizing options reports a fitting size of zero.
    @Published var contentHeight: CGFloat = 160
    /// The rail alone, which the pill's position is measured by.
    @Published var railHeight: CGFloat = 160
    @Published var suggestion: PillSuggestion?
    /// The meeting the card is about: the suggested one, or one picked from the list.
    @Published var selected: UpcomingEvent?
    @Published var dismissed: Set<String> = []
    var opened: Set<String> = []
    var windowFrame: CGRect?
    var hide: (Double) -> Void = { _ in }
    var moved: (CGFloat) -> Void = { _ in }
    var dropped: () -> Void = {}
}

/// Semantic colors, so the glass reads in light and dark like the rest of macOS.
private enum PillInk {
    /// Tiles on the glass: lighter than it in light mode, where a dark tint stacked up to grey on grey.
    static let surface = Color(nsColor: NSColor(name: nil) { appearance in
        NSColor(white: 1, alpha: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 0.09 : 0.55)
    })
    static let hairline = Color.primary.opacity(0.12)
    static let ink = Color.primary
    /// Stronger than the system secondary, which fades out on glass over a busy desktop.
    static let secondary = Color.primary.opacity(0.68)
}

extension View {
    /// Liquid Glass on macOS 26 and later, frosted material before it.
    @ViewBuilder func pillGlass<S: Shape>(_ shape: S) -> some View {
        // The macOS 26 SDK ships with Swift 6.2. Older toolchains build the frosted version only.
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            pillFrost(shape)
        }
        #else
        pillFrost(shape)
        #endif
    }

    private func pillFrost<S: Shape>(_ shape: S) -> some View {
        background(.ultraThinMaterial, in: shape)
            .overlay(shape.stroke(PillInk.hairline, lineWidth: 0.5))
    }
}

struct SidePillView: View {
    @ObservedObject var model: PillModel
    @ObservedObject var agent: Agent
    @ObservedObject var calendar: CalendarWatch
    let actions: SidePill.Actions
    @State private var peekTask: Task<Void, Never>?

    var body: some View {
        HStack(alignment: .top, spacing: SidePill.gap) {
            if model.expanded {
                PillCard(model: model, agent: agent, calendar: calendar)
                    .frame(width: SidePill.cardWidth)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            } else if model.peeking {
                PillPeek(agent: agent, calendar: calendar)
                    .frame(width: SidePill.peekWidth)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                    .onTapGesture { model.expanded = true }
            }
            rail
        }
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            if height > 0, abs(height - model.contentHeight) > 0.5 { model.contentHeight = height }
        }
        .onHover { inside in
            peekTask?.cancel()
            guard !model.expanded else { return }
            // Rests for a moment before showing; leaves at once.
            if inside {
                peekTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 450_000_000)
                    if !Task.isCancelled { model.peeking = true }
                }
            } else {
                model.peeking = false
            }
        }
        .foregroundStyle(PillInk.ink)
        .animation(.spring(response: 0.32, dampingFraction: 0.82), value: model.expanded)
        .animation(.spring(response: 0.28, dampingFraction: 0.85), value: model.peeking)
    }

    // MARK: Rail

    private var rail: some View {
        VStack(spacing: 10) {
            flame
            dashboard
            power
            mic
            modeBadge
            if let label = countdown {
                Text(label)
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(soon ? Brand.flame : PillInk.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .help(calendar.next?.title ?? "")
            }
            menu
        }
        .padding(.vertical, 12)
        .frame(width: SidePill.railWidth - 6)
        .pillGlass(Capsule(style: .continuous))
        .padding(.trailing, 6)
        .frame(width: SidePill.railWidth)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            if height > 0, abs(height - model.railHeight) > 0.5 { model.railHeight = height }
        }
    }

    /// The full-size Jarvis: numbers, calendar, talk, T3 threads.
    private var dashboard: some View {
        Button { actions.openDashboard(model.windowFrame) } label: {
            Image(systemName: "square.grid.2x2.fill")
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 28, height: 28)
                .background(Circle().fill(PillInk.surface))
                .foregroundStyle(PillInk.secondary)
        }
        .buttonStyle(PillPress())
        .help("Open the Jarvis dashboard (Option Shift H)")
    }

    /// One click: talk, click again, and the cleaned-up text lands where the cursor was.
    private var mic: some View {
        let on = agent.isTranscribing
        return Button { agent.toggleTranscribing() } label: {
            ZStack {
                if agent.isFormatting {
                    ProgressView().controlSize(.small).scaleEffect(0.7)
                } else {
                    Image(systemName: on ? "waveform" : "mic.fill").font(.system(size: 12, weight: .semibold))
                }
            }
            .frame(width: 28, height: 28)
            .background(Circle().fill(on ? Brand.ember : PillInk.surface))
            .foregroundStyle(on ? Color.white : PillInk.secondary)
            .shadow(color: Brand.ember.opacity(on ? 0.7 : 0), radius: on ? 8 : 0)
            .animation(.spring(response: 0.3, dampingFraction: 0.6), value: on)
        }
        .buttonStyle(PillPress())
        .help(on ? "Listening. Click when you're done and it types it for you." : "Transcribe: talk, click again, and it types it where your cursor is (Option Shift D).")
    }

    /// Opens the card; drag it to move the pill up or down the edge.
    private var flame: some View {
        ZStack(alignment: .topTrailing) {
            FlameShape().fill(Brand.gradient).frame(width: 15, height: 20)
            if model.suggestion != nil && !model.expanded {
                Circle().fill(Brand.flame).frame(width: 7, height: 7).overlay(Circle().stroke(Color.white.opacity(0.8), lineWidth: 1)).offset(x: 5, y: -3)
            }
        }
        .frame(width: 30, height: 28)
        .contentShape(Rectangle())
        .onTapGesture { model.expanded.toggle() }
        // Screen coordinates: the window moves under the gesture, so its own would jitter.
        .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { _ in model.moved(NSEvent.mouseLocation.y) }
            .onEnded { _ in model.dropped() })
        .help("Jarvis. Click to open, drag to move.")
    }

    /// Jarvis mode: a call, with the pointer following the mouse. Again to hang up.
    private var power: some View {
        let on = agent.isOnCall
        return Button {
            if on { agent.hangUp() } else { agent.start() }
        } label: {
            Image(systemName: "power")
                .font(.system(size: 12, weight: .bold))
                .frame(width: 28, height: 28)
                .background(Circle().fill(on ? Brand.flame : PillInk.surface))
                .foregroundStyle(on ? Color.white : PillInk.secondary)
                .shadow(color: Brand.flame.opacity(on ? 0.7 : 0), radius: on ? 8 : 0)
                .animation(.spring(response: 0.3, dampingFraction: 0.6), value: on)
        }
        .buttonStyle(PillPress())
        .help(on ? "Jarvis mode is on. Click to hang up." : "Turn on Jarvis mode: it listens and follows your mouse.")
    }

    private var modeBadge: some View {
        Group {
            if agent.inMeeting {
                Image(systemName: "person.2.wave.2.fill").foregroundStyle(Brand.flame).help("Meeting mode is live")
            } else {
                Image(systemName: agent.autoRoute ? "wand.and.stars" : agent.mode.icon)
                    .foregroundStyle(PillInk.secondary)
                    .help(agent.autoRoute ? "Auto mode" : "\(agent.mode.title) mode")
            }
        }
        .font(.system(size: 12, weight: .medium))
        .frame(height: 16)
    }

    private var menu: some View {
        Menu {
            Section("Mode") {
                Button { agent.setAutoRoute(true) } label: { check("Auto", agent.autoRoute) }
                ForEach(Mode.allCases, id: \.self) { mode in
                    Button { agent.pickMode(mode) } label: { check(mode.title, !agent.autoRoute && agent.mode == mode) }
                }
            }
            Button(agent.inMeeting ? "End meeting mode" : "Meeting mode") {
                let event = model.selected ?? calendar.next
                agent.toggleMeeting(title: agent.inMeeting ? nil : event?.title, goal: event.map(MeetingPrep.load))
            }
            Button(agent.isTranscribing ? "Stop transcribing" : "Transcribe") { agent.toggleTranscribing() }
            Divider()
            Button("Dashboard") { actions.openDashboard(model.windowFrame) }
            Button("Board") { actions.openBoard() }
            Button("Task sheet") { actions.openTasks() }
            Button("Jarvis panel") { actions.openPanel() }
            Divider()
            Button("Hide for an hour") { model.hide(1) }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 13, weight: .bold)).frame(width: 28, height: 20)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(height: 14)
        .foregroundStyle(PillInk.secondary)
        .help("Modes and more")
    }

    private func check(_ title: String, _ on: Bool) -> some View {
        Text((on ? "✓  " : "     ") + title)
    }

    private var soon: Bool {
        guard let next = calendar.next else { return false }
        return next.start.timeIntervalSince(calendar.now) <= 5 * 60
    }

    /// Minutes to the next meeting when it is within the hour, "now" while it runs.
    private var countdown: String? {
        guard let next = calendar.next else { return nil }
        let minutes = Int((next.start.timeIntervalSince(calendar.now) / 60).rounded(.up))
        if minutes <= 0 { return "now" }
        return minutes <= 60 ? "\(minutes)m" : nil
    }
}

/// The open card: suggestion, the meeting it is about, next up, and a box to ask Jarvis.
struct PillCard: View {
    @ObservedObject var model: PillModel
    @ObservedObject var agent: Agent
    @ObservedObject var calendar: CalendarWatch

    @State private var ask = ""
    @State private var notes = ""
    /// The event itself: one that ended leaves the calendar list, and its notes still have to be saved.
    @State private var notesFor: UpcomingEvent?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if case let .callApp(app) = model.suggestion { callAppBanner(app) }
            if let event = model.selected ?? model.suggestion?.event { meeting(event) }
            nextUp
            askBox
        }
        .padding(16)
        .pillGlass(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .onDisappear(perform: saveNotes)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Circle().fill(agent.isOnCall || agent.inMeeting ? Brand.flame : PillInk.secondary.opacity(0.5)).frame(width: 6, height: 6)
            Text(status).font(.system(size: 12, weight: .medium)).foregroundStyle(PillInk.secondary).lineLimit(1)
            Spacer()
            Button { model.expanded = false } label: {
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(PillInk.secondary)
            }
            .buttonStyle(.plain)
        }
    }

    private var status: String {
        if agent.inMeeting { return "Meeting mode is live" }
        let mode = agent.autoRoute ? "Auto" : agent.mode.title
        switch agent.phase {
        case .ready: return "Jarvis mode · \(mode)"
        case .connecting: return "Connecting…"
        case let .failed(message): return message
        case .off, .disconnected: return "Idle · \(mode)"
        }
    }

    // MARK: Meeting

    private func meeting(_ event: UpcomingEvent) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(when(event)).font(.system(size: 11, weight: .semibold)).foregroundStyle(Dash.accent)
                    Text(event.title).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                    if !event.attendees.isEmpty {
                        Text(event.attendees.prefix(3).joined(separator: ", ") + (event.attendees.count > 3 ? " +\(event.attendees.count - 3)" : ""))
                            .font(.system(size: 11)).foregroundStyle(PillInk.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if let key = model.suggestion?.key, model.suggestion?.event == event {
                    Button {
                        model.dismissed.insert(key)
                        model.suggestion = nil
                        model.selected = nil
                    } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(PillInk.secondary) }
                        .buttonStyle(.plain)
                        .help("Dismiss")
                }
            }
            HStack(spacing: 6) {
                if let join = event.joinURL {
                    chip("Join", icon: "video.fill", filled: true) { NSWorkspace.shared.open(join) }
                }
                chip(agent.inMeeting ? "End" : "Meeting", icon: "person.2.wave.2") {
                    saveNotes()
                    agent.toggleMeeting(title: agent.inMeeting ? nil : event.title, goal: agent.inMeeting ? nil : MeetingPrep.load(event))
                }
                chip("Brief me", icon: "sparkles") { agent.ask(Self.briefRequest(event, notes: notes)) }
            }
            if !event.docs.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(event.docs.prefix(3), id: \.self) { url in
                        Button { NSWorkspace.shared.open(url) } label: {
                            Label(Self.docName(url), systemImage: "doc.text").font(.system(size: 11)).lineLimit(1)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(PillInk.ink.opacity(0.85))
                    }
                }
            }
            ZStack(alignment: .topLeading) {
                if notes.isEmpty {
                    Text("Draft: agenda, questions, what you want out of it…")
                        .font(.system(size: 12)).foregroundStyle(PillInk.secondary.opacity(0.7)).padding(.horizontal, 5).padding(.vertical, 8)
                }
                TextEditor(text: $notes)
                    .font(.system(size: 12))
                    .scrollContentBackground(.hidden)
                    .frame(height: 70)
            }
            .padding(4)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(PillInk.surface))
            .onAppear { loadNotes(event) }
            .onChange(of: event.id) { _, _ in loadNotes(event) }
        }
        .padding(11)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(PillInk.surface))
    }

    private func loadNotes(_ event: UpcomingEvent) {
        saveNotes()
        notesFor = event
        notes = MeetingPrep.load(event)
    }

    private func saveNotes() {
        guard let event = notesFor else { return }
        let text = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if text != MeetingPrep.load(event) { MeetingPrep.save(text, for: event) }
    }

    private func when(_ event: UpcomingEvent) -> String {
        let minutes = Int((event.start.timeIntervalSince(calendar.now) / 60).rounded(.up))
        if minutes <= 0 { return event.end > calendar.now ? "Now" : "Ended" }
        if minutes < 60 { return "In \(minutes) min" }
        return event.start.formatted(date: .omitted, time: .shortened)
    }

    static func briefRequest(_ event: UpcomingEvent, notes: String) -> String {
        var lines = ["Brief me for my meeting \"\(event.title)\" at \(event.start.formatted(date: .omitted, time: .shortened))."]
        if !event.attendees.isEmpty { lines.append("With: \(event.attendees.joined(separator: ", ")).") }
        if !event.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { lines.append("Invite notes: \(event.notes.prefix(600))") }
        if !notes.isEmpty { lines.append("My draft: \(notes.prefix(600))") }
        lines.append("Who they are, what we last talked about, and 3 things I should ask or push for. Keep it short; put it on the board.")
        return lines.joined(separator: "\n")
    }

    static func docName(_ url: URL) -> String {
        let host = url.host?.replacingOccurrences(of: "www.", with: "") ?? "Doc"
        if host.contains("docs.google.com") { return "Google Doc" }
        if host.contains("drive.google.com") { return "Drive file" }
        if host.contains("notion") { return "Notion page" }
        return host
    }

    private func callAppBanner(_ app: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "video").foregroundStyle(Brand.flame)
            Text("On a call in \(app)?").font(.system(size: 12))
            Spacer()
            chip("Meeting mode", icon: "person.2.wave.2", filled: true) {
                agent.toggleMeeting(title: calendar.next.flatMap { $0.start <= calendar.now.addingTimeInterval(600) ? $0.title : nil })
            }
            Button {
                if let key = model.suggestion?.key { model.dismissed.insert(key) }
                model.suggestion = nil
            } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(PillInk.secondary) }
                .buttonStyle(.plain)
        }
    }

    // MARK: Next up

    @ViewBuilder private var nextUp: some View {
        switch calendar.access {
        case .unknown:
            setupRow("Show your Google Calendar here", button: "Connect") { calendar.checkAccess(asking: true) }
        case .denied:
            setupRow("Jarvis can't see your calendars", button: "Allow") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!)
            }
        case .granted:
            let shown = model.selected ?? model.suggestion?.event
            let rest = calendar.events.filter { $0.id != shown?.id }.prefix(3)
            if calendar.events.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Nothing else on your calendar today.").font(.system(size: 12)).foregroundStyle(PillInk.secondary)
                    Text("No Google events? Add your Google account in System Settings > Internet Accounts.")
                        .font(.system(size: 10)).foregroundStyle(PillInk.secondary.opacity(0.7)).fixedSize(horizontal: false, vertical: true)
                }
            } else if !rest.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("NEXT UP").font(.system(size: 10, weight: .semibold)).foregroundStyle(PillInk.secondary)
                    ForEach(Array(rest)) { event in
                        Button { model.selected = event } label: {
                            HStack(spacing: 8) {
                                Text(event.start.formatted(date: .omitted, time: .shortened))
                                    .font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(PillInk.secondary)
                                    .frame(width: Dash.clockWidth, alignment: .leading)
                                Text(event.title).font(.system(size: 12)).lineLimit(1)
                                Spacer(minLength: 0)
                                if event.joinURL != nil { Image(systemName: "video").font(.system(size: 10)).foregroundStyle(PillInk.secondary) }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func setupRow(_ text: String, button: String, action: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: "calendar").foregroundStyle(PillInk.secondary)
            Text(text).font(.system(size: 12)).foregroundStyle(PillInk.secondary)
            Spacer()
            chip(button, icon: nil, filled: true, action: action)
        }
    }

    // MARK: Ask

    private var askBox: some View {
        HStack(spacing: 8) {
            PointerShape().fill(Brand.gradient).frame(width: 12, height: 12)
            TextField("Ask Jarvis…", text: $ask)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .onSubmit {
                    let text = ask.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { return }
                    ask = ""
                    model.expanded = false
                    agent.ask(text)
                }
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(Capsule(style: .continuous).fill(PillInk.surface))
    }

    private func chip(_ title: String, icon: String?, filled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let icon { Image(systemName: icon).font(.system(size: 10, weight: .semibold)) }
                Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1)
            }
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(Capsule().fill(filled ? Dash.fill : PillInk.surface))
            .foregroundStyle(filled ? Color.white : PillInk.ink)
        }
        .buttonStyle(.plain)
    }
}

/// Rail buttons grow a touch under the mouse and dip when pressed.
struct PillPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { PressBody(configuration: configuration) }

    private struct PressBody: View {
        let configuration: ButtonStyleConfiguration
        @State private var hover = false

        var body: some View {
            configuration.label
                .scaleEffect(configuration.isPressed ? 0.9 : hover ? 1.08 : 1)
                .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
                .animation(.easeOut(duration: 0.12), value: hover)
                .onHover { hover = $0 }
        }
    }
}

/// The hover card: what Jarvis is doing right now and the next meeting, at a glance.
struct PillPeek: View {
    @ObservedObject var agent: Agent
    @ObservedObject var calendar: CalendarWatch

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(agent.isOnCall || agent.inMeeting || agent.isTranscribing ? Brand.flame : PillInk.secondary.opacity(0.5)).frame(width: 6, height: 6)
                Text(status).font(.system(size: 11, weight: .semibold)).lineLimit(1)
            }
            if let working = JarvisTasks.shared.items.first(where: { $0.state == .working && $0.kind != .todo }) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "ellipsis.circle.fill").foregroundStyle(Dash.accent)
                    Text(working.title).foregroundStyle(PillInk.secondary).lineLimit(2)
                }
                .font(.system(size: 11))
            }
            if let next = calendar.next {
                VStack(alignment: .leading, spacing: 1) {
                    Text(when(next)).font(.system(size: 10, weight: .semibold)).foregroundStyle(Dash.accent)
                    Text(next.title).font(.system(size: 12, weight: .medium)).lineLimit(2)
                }
            } else if calendar.access == .granted {
                Text("No more meetings today").font(.system(size: 11)).foregroundStyle(PillInk.secondary)
            }
            Text("Click for more").font(.system(size: 10)).foregroundStyle(PillInk.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .pillGlass(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var status: String {
        if agent.inMeeting { return "Meeting mode is live" }
        if agent.isTranscribing { return "Listening to type" }
        if agent.isOnCall { return "Jarvis is listening" }
        return "Jarvis · \(agent.autoRoute ? "Auto" : agent.mode.title)"
    }

    private func when(_ event: UpcomingEvent) -> String {
        let minutes = Int((event.start.timeIntervalSince(calendar.now) / 60).rounded(.up))
        if minutes <= 0 { return "NOW" }
        if minutes < 60 { return "IN \(minutes) MIN" }
        return event.start.formatted(date: .omitted, time: .shortened).uppercased()
    }
}
