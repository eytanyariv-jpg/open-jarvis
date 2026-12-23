import AppKit
import SwiftUI

// MARK: Data

/// Business numbers from an optional read-only endpoint you host (JARVIS_DASHBOARD_URL, Bearer
/// JARVIS_DASHBOARD_TOKEN); the JSON shape is in docs/dashboard.md. Each section may fail on its own.
struct DashboardData: Equatable, Sendable {
    struct Reply: Equatable, Sendable, Identifiable {
        var id: String { from + received }
        let from: String
        let subject: String
        let snippet: String
        let intent: String?
        let received: String
    }

    struct Email: Equatable, Sendable {
        var sentToday = 0, sentWeek = 0, repliesWeek = 0, bouncesWeek = 0, activeLeads = 0
        var replies: [Reply] = []
        var sentByDay: [String: Int] = [:]
    }

    struct Approval: Equatable, Sendable, Identifiable {
        let id: String
        let kind: String
        let summary: String
    }

    struct Investor: Equatable, Sendable, Identifiable {
        var id: String { url + name }
        let name: String
        let firm: String
        let status: String
        let summary: String
        let url: String
    }

    struct Investors: Equatable, Sendable {
        var contacted = 0, replied = 0, interested = 0, needsApproval = 0
        var recent: [Investor] = []
        var note: String?
    }

    var email: Email?
    var emailError: String?
    var approvals: [Approval] = []
    var approvalsWaiting = 0
    var investors: Investors?
    var investorsError: String?

    nonisolated static func parse(_ json: [String: Any]) -> DashboardData {
        func int(_ object: [String: Any], _ key: String) -> Int { (object[key] as? NSNumber)?.intValue ?? 0 }
        func str(_ object: [String: Any], _ key: String) -> String { object[key] as? String ?? "" }
        var data = DashboardData()
        if let email = json["email"] as? [String: Any] {
            if let error = email["error"] as? String { data.emailError = error } else {
                data.email = Email(sentToday: int(email, "sentToday"), sentWeek: int(email, "sentWeek"), repliesWeek: int(email, "repliesWeek"),
                                   bouncesWeek: int(email, "bouncesWeek"), activeLeads: int(email, "activeLeads"),
                                   replies: (email["replies"] as? [[String: Any]] ?? []).map {
                                       Reply(from: str($0, "from_email"), subject: str($0, "subject"), snippet: str($0, "snippet"),
                                             intent: $0["intent"] as? String, received: str($0, "received_at"))
                                   },
                                   sentByDay: (email["sentByDay"] as? [String: Any] ?? [:]).compactMapValues { ($0 as? NSNumber)?.intValue })
            }
        }
        if let approvals = json["approvals"] as? [String: Any], approvals["error"] == nil {
            data.approvalsWaiting = int(approvals, "waiting")
            data.approvals = (approvals["items"] as? [[String: Any]] ?? []).map {
                Approval(id: str($0, "id"), kind: str($0, "kind"), summary: str($0, "summary"))
            }
        }
        if let investors = json["investors"] as? [String: Any] {
            if let error = investors["error"] as? String { data.investorsError = error }
            else if investors["measured"] as? Bool == true {
                data.investors = Investors(contacted: int(investors, "contacted"), replied: int(investors, "replied"),
                                           interested: int(investors, "interested"), needsApproval: int(investors, "needsApproval"),
                                           recent: (investors["recent"] as? [[String: Any]] ?? []).map {
                                               Investor(name: str($0, "name"), firm: str($0, "firm"), status: str($0, "status"),
                                                        summary: str($0, "summary"), url: str($0, "url"))
                                           })
            } else {
                data.investors = Investors(note: investors["note"] as? String)
            }
        }
        return data
    }

    /// The last `days` days of sends in the Mac's time zone, oldest first, empty days kept.
    nonisolated static func bars(_ byDay: [String: Int], now: Date, days: Int = 14, timeZone: TimeZone = .current) -> [(day: String, sent: Int)] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return (0..<days).reversed().map { back in
            let day = Savings.dayKey(back, before: now, calendar: calendar)
            return (day, byDay[day] ?? 0)
        }
    }

    nonisolated static func rate(sent: Int, replies: Int) -> String {
        guard sent > 0 else { return "0%" }
        let rate = Double(replies) / Double(sent) * 100
        return rate > 0 && rate < 1 ? String(format: "%.1f%%", rate) : "\(Int(rate.rounded()))%"
    }
}

/// A T3 thread in Jarvis's home project, for the dashboard's Threads list.
struct ThreadRow: Equatable, Sendable, Identifiable {
    let id: String
    let title: String
    let status: String
    let needsInput: Bool

    nonisolated static func parse(_ output: String) -> [ThreadRow] {
        guard let start = output.firstIndex(of: "["),
              let list = try? JSONSerialization.jsonObject(with: Data(output[start...].utf8)) as? [[String: Any]] else { return [] }
        return list.prefix(12).map {
            ThreadRow(id: $0["threadId"] as? String ?? "?", title: ($0["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Untitled",
                      status: $0["status"] as? String ?? "", needsInput: $0["waitingForInput"] as? Bool ?? false)
        }
    }
}

@MainActor
final class DashboardStore: ObservableObject {
    static let shared = DashboardStore()
    nonisolated static var configured: Bool { Settings.config("JARVIS_DASHBOARD_URL")?.hasPrefix("https://") == true }

    @Published private(set) var data: DashboardData?
    @Published private(set) var problem: String?
    @Published private(set) var loading = false
    @Published private(set) var updated: Date?
    @Published private(set) var threads: [ThreadRow] = []
    @Published private(set) var threadsProblem: String?
    @Published var openThread: String?
    @Published private(set) var threadText: [String: String] = [:]
    private var timer: Timer?

    /// While the window is open: now, then every two minutes.
    func watch(_ on: Bool) {
        timer?.invalidate()
        timer = nil
        guard on else { return }
        refresh()
        let timer = Timer(timeInterval: 120, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func refresh() {
        guard !loading else { return }
        loading = true
        Task {
            async let numbers = Self.fetch()
            async let list = Self.homeThreads()
            let (result, rows) = await (numbers, list)
            switch result {
            case let .success(data): (self.data, self.problem) = (data, nil)
            case let .failure(error): self.problem = error.localizedDescription
            }
            switch rows {
            case let .success(rows): (self.threads, self.threadsProblem) = (rows, nil)
            case let .failure(error): self.threadsProblem = error.localizedDescription
            }
            self.updated = Date()
            self.loading = false
        }
    }

    func read(_ thread: ThreadRow) {
        openThread = openThread == thread.id ? nil : thread.id
        guard openThread != nil else { return }
        // Read again each time: the thread may have moved on, or couldn't be read before.
        if threadText[thread.id] == nil { threadText[thread.id] = "Reading…" }
        Task {
            let text = (try? await JarvisLink.read(thread: thread.id)) ?? "Couldn't read this thread."
            self.threadText[thread.id] = text
        }
    }

    nonisolated static func fetch() async -> Result<DashboardData, Error> {
        guard let token = Settings.config("JARVIS_DASHBOARD_TOKEN") else {
            return .failure(ActionError("Add JARVIS_DASHBOARD_URL and JARVIS_DASHBOARD_TOKEN to ~/.config/open-jarvis/jarvis.env to see your numbers."))
        }
        guard let address = Settings.config("JARVIS_DASHBOARD_URL").flatMap({ $0.hasPrefix("https://") ? $0 : nil }) else { return .failure(ActionError("Set JARVIS_DASHBOARD_URL (https) to see your numbers.")) }
        guard let url = URL(string: address) else { return .failure(ActionError("The dashboard address is wrong.")) }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        do {
            let (body, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401 { return .failure(ActionError("The dashboard key was refused.")) }
            guard status == 200, let json = try JSONSerialization.jsonObject(with: body) as? [String: Any] else {
                return .failure(ActionError("The dashboard answered \(status)."))
            }
            return .success(DashboardData.parse(json))
        } catch {
            return .failure(error)
        }
    }

    /// Jarvis's home project (~/work) on this Mac's T3 server.
    nonisolated static func homeThreads() async -> Result<[ThreadRow], Error> {
        let project = Settings.config("JARVIS_HOME_PROJECT") ?? "~/work"
        do {
            let output = try await JarvisLink.t3(["thread", "list", "--json", "--project", JarvisLink.expand(project)], input: nil, timeout: 30)
            return .success(ThreadRow.parse(output))
        } catch {
            return .failure(error)
        }
    }
}

// MARK: Window

/// The full-size Jarvis: your numbers (if configured), today's meetings, a conversation with Jarvis and its
/// T3 threads. Opens from the side pill, growing out of it.
@MainActor
final class DashboardWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let agent: Agent
    var openBoard: () -> Void = {}

    init(agent: Agent) { self.agent = agent }

    var isOpen: Bool { window?.isVisible == true }

    func toggle(from origin: CGRect? = nil) {
        if isOpen { close() } else { show(from: origin) }
    }

    func show(from origin: CGRect? = nil) {
        let window = self.window ?? make()
        self.window = window
        let area = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let size = CGSize(width: max(1040, min(1180, area.width - 80)), height: min(740, area.height - 60))
        let target = CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height).integral
        DashboardStore.shared.watch(true)
        NSApp.activate()
        // Grows out of the pill: starts small where it was clicked, eases to full size.
        if !window.isVisible, let origin {
            window.setFrame(CGRect(x: origin.midX - 60, y: origin.midY - 40, width: 120, height: 80), display: false)
            window.alphaValue = 0
            window.makeKeyAndOrderFront(nil)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.32
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
                window.animator().setFrame(target, display: true)
                window.animator().alphaValue = 1
            }
        } else {
            if !window.isVisible { window.setFrame(target, display: false) }
            window.alphaValue = 1
            window.makeKeyAndOrderFront(nil)
        }
    }

    func close() {
        guard let window else { return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.16
            window.animator().alphaValue = 0
        }, completionHandler: { MainActor.assumeIsolated { window.orderOut(nil); window.alphaValue = 1 } })
        DashboardStore.shared.watch(false)
    }

    func windowWillClose(_ notification: Notification) { DashboardStore.shared.watch(false) }

    private func make() -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1100, height: 720),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Jarvis"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.minSize = CGSize(width: 1040, height: 600)
        window.collectionBehavior = [.fullScreenPrimary, .moveToActiveSpace]
        window.delegate = self
        window.contentView = NSHostingView(rootView: DashboardView(agent: agent, store: .shared, calendar: .shared,
                                                                   openBoard: { [weak self] in self?.openBoard() },
                                                                   close: { [weak self] in self?.close() }))
        return window
    }
}

// MARK: Views

enum Dash {
    /// Text and icons: #c2410c, same as the iPhone app, and a brighter orange on dark so it stays readable.
    static let accent = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(red: 0.98, green: 0.55, blue: 0.26, alpha: 1) : NSColor(red: 0.76, green: 0.25, blue: 0.05, alpha: 1)
    })
    /// Behind white text, in both modes.
    static let fill = Color(red: 0.76, green: 0.25, blue: 0.05)
    static let fillGradient = LinearGradient(colors: [Color(red: 0.85, green: 0.33, blue: 0.07), Color(red: 0.68, green: 0.19, blue: 0.06)], startPoint: .topLeading, endPoint: .bottomTrailing)
    /// Room for a time like "12:30 PM", or less where the Mac shows 24-hour times.
    static let clockWidth: CGFloat = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current)?.contains("a") == true ? 58 : 38
    static let card = Color.primary.opacity(0.05)
    static let hairline = Color.primary.opacity(0.08)
}

struct DashboardView: View {
    @ObservedObject var agent: Agent
    @ObservedObject var store: DashboardStore
    @ObservedObject var calendar: CalendarWatch
    let openBoard: () -> Void
    var close: () -> Void = {}

    @State private var shown = false
    private static let shadowRoom: CGFloat = 8

    var body: some View {
        VStack(spacing: 0) {
            shortcuts
            DashHeader(agent: agent, store: store, openBoard: openBoard)
                .padding(.horizontal, 28).padding(.top, 10).padding(.bottom, 20)
                .appear(shown, delay: 0)
            HStack(alignment: .top, spacing: 16) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let data = store.data, data.approvalsWaiting > 0 { ApprovalsBanner(data: data, agent: agent).appear(shown, delay: 0.05) }
                        if DashboardStore.configured, let problem = store.problem, store.data == nil { DashCard(title: "Numbers", icon: "flame") { Text(problem).font(.callout).foregroundStyle(.secondary) } }
                        // Two columns that stack on their own, so a short card never leaves a hole beside a tall one.
                        HStack(alignment: .top, spacing: 16) {
                            VStack(spacing: 16) {
                                if DashboardStore.configured {
                                    EmailCard(data: store.data).appear(shown, delay: 0.08)
                                    RepliesCard(data: store.data, agent: agent).appear(shown, delay: 0.14)
                                    InvestorsCard(data: store.data).appear(shown, delay: 0.17)
                                }
                            }
                            VStack(spacing: 16) {
                                TodayCard(calendar: calendar, agent: agent).appear(shown, delay: 0.11)
                                TodosCard().appear(shown, delay: 0.15)
                                MeetingsCard(store: store).appear(shown, delay: 0.18)
                            }
                            .frame(width: 264)
                        }
                    }
                    // Room for the cards' shadows, which the scroll view would cut off.
                    .padding(.horizontal, Self.shadowRoom).padding(.top, 4).padding(.bottom, 24)
                }
                .scrollIndicators(.never)
                .padding(.horizontal, -Self.shadowRoom).padding(.top, -4)
                VStack(spacing: 16) {
                    TalkCard(agent: agent).appear(shown, delay: 0.1)
                    ThreadsCard(store: store).appear(shown, delay: 0.16)
                }
                .frame(width: 336)
                .padding(.bottom, 24)
            }
            .padding(.horizontal, 28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(DashBackground())
        .onAppear { shown = true }
        .onDisappear { shown = false }
    }

    /// Cmd+R refreshes, Esc closes. Invisible buttons, so the shortcuts work anywhere in the window.
    private var shortcuts: some View {
        ZStack {
            Button("Refresh") { store.refresh() }.keyboardShortcut("r", modifiers: .command)
            Button("Close") { close() }.keyboardShortcut(.cancelAction)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}

private extension View {
    /// Cards slide up and fade in one after another when the window opens. One shot, no loop.
    func appear(_ shown: Bool, delay: Double) -> some View {
        opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 14)
            .animation(.spring(response: 0.5, dampingFraction: 0.85).delay(delay), value: shown)
    }
}

/// Liquid Glass over the desktop on macOS 26 and later, with a faint flame glow in one corner.
private struct DashBackground: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        ZStack {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                Color.clear.glassEffect(.regular, in: shape)
            } else {
                shape.fill(.ultraThinMaterial)
            }
            #else
            shape.fill(.ultraThinMaterial)
            #endif
            // Light: warm paper, nearly solid, or a dark desktop behind it turns it grey. Dark: deepen the glass.
            shape.fill(scheme == .light
                ? LinearGradient(colors: [Color(red: 1, green: 0.995, blue: 0.985).opacity(0.97), Color(red: 0.985, green: 0.965, blue: 0.945).opacity(0.95)], startPoint: .top, endPoint: .bottom)
                : LinearGradient(colors: [Color.black.opacity(0.30), Color.black.opacity(0.42)], startPoint: .top, endPoint: .bottom))
            RadialGradient(colors: [Brand.flame.opacity(scheme == .light ? 0.14 : 0.20), .clear], center: .topLeading, startRadius: 10, endRadius: 560)
                .clipShape(shape)
            RadialGradient(colors: [Color(red: 0.35, green: 0.40, blue: 0.95).opacity(scheme == .light ? 0.06 : 0.12), .clear], center: .bottomTrailing, startRadius: 10, endRadius: 620)
                .clipShape(shape)
        }
        .allowsHitTesting(false)
        .ignoresSafeArea()
    }
}

/// Cards: near-white with a soft shadow in light mode, a lifted dark tile in dark mode.
/// They rise a little under the mouse.
private struct CardSurface: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @State private var hover = false
    var radius: CGFloat = 18

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(shape.fill(scheme == .light ? Color.white : Color.white.opacity(0.07)))
            .overlay(shape.strokeBorder(scheme == .light ? Color.black.opacity(0.06) : Color.white.opacity(0.09)))
            .shadow(color: .black.opacity(scheme == .light ? (hover ? 0.10 : 0.05) : 0), radius: hover ? 14 : 8, y: hover ? 6 : 3)
            .offset(y: hover ? -1 : 0)
            .animation(.easeOut(duration: 0.15), value: hover)
            .onHover { hover = $0 }
    }
}

extension View {
    fileprivate func cardSurface(radius: CGFloat = 18) -> some View { modifier(CardSurface(radius: radius)) }
}

struct DashCard<Content: View>: View {
    let title: String
    let icon: String
    var trailing: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 7) {
                Image(systemName: icon).foregroundStyle(Dash.accent)
                Text(title).font(.system(size: 13, weight: .semibold))
                Spacer()
                if let trailing { Text(trailing).font(.system(size: 11)).foregroundStyle(.secondary) }
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }
}

private struct DashHeader: View {
    @ObservedObject var agent: Agent
    @ObservedObject var store: DashboardStore
    let openBoard: () -> Void
    @State private var hover = false

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        let part = hour < 12 ? "Good morning" : hour < 18 ? "Good afternoon" : "Good evening"
        return "\(part), \(Settings.firstName)"
    }

    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            Button { agent.isOnCall ? agent.hangUp() : agent.start() } label: {
                ZStack {
                    Circle().fill(Brand.gradient.opacity(agent.isOnCall ? 0.35 : 0.18)).frame(width: 64, height: 64)
                        .scaleEffect(agent.isOnCall ? 1.12 : hover ? 1.05 : 1)
                    Circle().strokeBorder(Brand.flame.opacity(agent.isOnCall ? 0.9 : 0.25), lineWidth: 2).frame(width: 64, height: 64)
                    FlameShape().fill(Brand.gradient).frame(width: 24, height: 32)
                }
                .animation(.spring(response: 0.35, dampingFraction: 0.6), value: agent.isOnCall)
                .animation(.easeOut(duration: 0.15), value: hover)
            }
            .buttonStyle(.plain)
            .onHover { hover = $0 }
            .help(agent.isOnCall ? "Jarvis is listening. Click to hang up." : "Click to talk to Jarvis")
            VStack(alignment: .leading, spacing: 4) {
                Text(greeting).font(.system(size: 26, weight: .bold, design: .rounded))
                Text(status).font(.system(size: 13)).foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 8) {
                action("Talk", agent.isOnCall ? "waveform" : "mic.fill", on: agent.isOnCall) { agent.isOnCall ? agent.hangUp() : agent.start() }
                action("Transcribe", "text.cursor", on: agent.isTranscribing) { agent.toggleTranscribing() }
                action("Meeting", "person.2.wave.2", on: agent.inMeeting) { agent.toggleMeeting() }
                action("Board", "rectangle.3.group", on: false, perform: openBoard)
                action("T3 Code", "chevron.left.forwardslash.chevron.right", on: false) { Self.openT3() }
                Button { store.refresh() } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 12, weight: .semibold))
                        .rotationEffect(.degrees(store.loading ? 180 : 0))
                        .animation(.easeInOut(duration: 0.5), value: store.loading)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .help(store.updated.map { "Updated \($0.formatted(date: .omitted, time: .shortened))" } ?? "Refresh")
            }
        }
    }

    private var status: String {
        if agent.inMeeting { return "Meeting mode is live" }
        let mode = agent.autoRoute ? "Auto" : agent.mode.title
        switch agent.phase {
        case .ready: return "Listening · \(mode) mode"
        case .connecting: return "Connecting…"
        case let .failed(message): return message
        case .off, .disconnected: return Date().formatted(date: .complete, time: .omitted) + " · \(mode) mode"
        }
    }

    private func action(_ title: String, _ icon: String, on: Bool, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Label(title, systemImage: icon)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 12)
                .frame(height: 32)
                .foregroundStyle(on ? Color.white : Color.primary)
                .background(on ? AnyView(Capsule().fill(Dash.fillGradient)) : AnyView(Capsule().fill(.clear).cardSurface(radius: 16)))
                .shadow(color: Brand.flame.opacity(on ? 0.45 : 0), radius: 8, y: 2)
        }
        .buttonStyle(PressScale())
    }

    /// The T3 desktop app if it is installed, else the web app from JARVIS_T3_URL.
    static func openT3() {
        for name in ["Jarvis Code", "T3 Code", "T3 Code (Beta)", "T3 Code (Alpha)"] {
            if let url = Self.app(named: name) {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                return
            }
        }
        if let address = Settings.config("JARVIS_T3_URL"), let url = URL(string: address) { NSWorkspace.shared.open(url) }
    }

    private static func app(named name: String) -> URL? {
        let places = ["/Applications", NSHomeDirectory() + "/Applications"]
        return places.map { URL(fileURLWithPath: "\($0)/\(name).app") }.first { FileManager.default.fileExists(atPath: $0.path) }
    }
}

/// Buttons dip a little while pressed.
struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

private struct ApprovalsBanner: View {
    let data: DashboardData
    @ObservedObject var agent: Agent
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { open.toggle() } label: {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.seal.fill").foregroundStyle(.white)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(data.approvalsWaiting) waiting on you").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                        if !open, let first = data.approvals.first {
                            Text(first.summary).font(.system(size: 12)).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                        }
                    }
                    Spacer()
                    Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold)).foregroundStyle(.white.opacity(0.85))
                        .rotationEffect(.degrees(open ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                ForEach(data.approvals.prefix(6)) { item in
                    HStack(spacing: 8) {
                        Text(item.kind.uppercased()).font(.system(size: 9, weight: .bold)).foregroundStyle(.white.opacity(0.75)).frame(width: 52, alignment: .leading)
                        Text(item.summary).font(.system(size: 12)).foregroundStyle(.white).lineLimit(2)
                        Spacer(minLength: 6)
                        Button("Go through it") { agent.ask(DashboardPrompts.approval(item)) }
                            .buttonStyle(.plain)
                            .font(.system(size: 11, weight: .semibold))
                            .padding(.horizontal, 10).frame(height: 24)
                            .background(Capsule().fill(Color.white.opacity(0.22)))
                            .foregroundStyle(.white)
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: open)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Dash.fillGradient))
    }
}

private struct EmailCard: View {
    let data: DashboardData?

    var body: some View {
        DashCard(title: "Cold email", icon: "paperplane.fill", trailing: "last 7 days") {
            if let email = data?.email {
                HStack(spacing: 0) {
                    stat("\(email.sentToday)", "sent today")
                    Spacer(minLength: 8)
                    stat("\(email.sentWeek)", "this week")
                    Spacer(minLength: 8)
                    stat("\(email.repliesWeek)", "replies")
                    Spacer(minLength: 8)
                    stat(DashboardData.rate(sent: email.sentWeek, replies: email.repliesWeek), "reply rate")
                    Spacer(minLength: 8)
                    stat(email.activeLeads.formatted(), "active leads")
                }
                SendBars(bars: DashboardData.bars(email.sentByDay, now: Date()))
            } else if let error = data?.emailError {
                Text(error).font(.callout).foregroundStyle(.secondary)
            } else {
                Text("Loading…").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.system(size: 24, weight: .bold, design: .rounded).monospacedDigit()).contentTransition(.numericText())
                .lineLimit(1).fixedSize()
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).fixedSize()
        }
    }
}

/// Fourteen days of sends. The bars grow in when they first show.
private struct SendBars: View {
    let bars: [(day: String, sent: Int)]
    @State private var grown = false

    var body: some View {
        let top = max(1, bars.map(\.sent).max() ?? 1)
        VStack(spacing: 6) {
            HStack(alignment: .bottom, spacing: 5) {
                ForEach(Array(bars.enumerated()), id: \.offset) { index, bar in
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(bar.sent == 0 ? Color.primary.opacity(0.10) : Dash.accent.opacity(index == bars.count - 1 ? 1 : 0.45))
                        .frame(height: grown ? max(3, 64 * CGFloat(bar.sent) / CGFloat(top)) : 3)
                        .animation(.spring(response: 0.5, dampingFraction: 0.8).delay(Double(index) * 0.02), value: grown)
                        .help("\(Self.label(bar.day)): \(bar.sent) sent")
                }
            }
            .frame(height: 64, alignment: .bottom)
            HStack {
                Text(bars.first.map { Self.label($0.day) } ?? "")
                Spacer()
                Text("Best day \(top)").opacity(bars.contains { $0.sent > 0 } ? 1 : 0)
                Spacer()
                Text("Today")
            }
            .font(.system(size: 10)).foregroundStyle(.secondary)
        }
        .onAppear { grown = true }
    }

    /// "2026-12-03" as "Dec 3".
    private static func label(_ day: String) -> String {
        guard let date = try? Date(day, strategy: .iso8601.year().month().day()) else { return day }
        return date.formatted(Date.FormatStyle(timeZone: .gmt).month(.abbreviated).day())
    }
}

private struct TodayCard: View {
    @ObservedObject var calendar: CalendarWatch
    @ObservedObject var agent: Agent

    var body: some View {
        DashCard(title: "Today", icon: "calendar") {
            if calendar.access != .granted {
                Button("Show my calendar") { calendar.checkAccess(asking: true) }.buttonStyle(.link)
            } else if calendar.events.isEmpty {
                Text("Nothing else today.").font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(calendar.events.prefix(5)) { event in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(event.start.formatted(date: .omitted, time: .shortened))
                            .font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(.secondary).frame(width: Dash.clockWidth, alignment: .leading)
                        Text(event.title).font(.system(size: 12)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button { agent.ask(PillCard.briefRequest(event, notes: MeetingPrep.load(event))) } label: {
                            Image(systemName: "sparkles").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Brief me for this one")
                        if let join = event.joinURL {
                            Button { NSWorkspace.shared.open(join) } label: { Image(systemName: "video.fill").foregroundStyle(Dash.accent) }.buttonStyle(.plain).help("Join")
                        }
                    }
                }
            }
        }
    }
}

private struct RepliesCard: View {
    let data: DashboardData?
    @ObservedObject var agent: Agent
    @State private var hovered: String?

    var body: some View {
        DashCard(title: "Latest replies", icon: "arrowshape.turn.up.left.fill") {
            let replies = data?.email?.replies ?? []
            if replies.isEmpty {
                Text(data == nil ? "Loading…" : "No replies yet this week.").font(.callout).foregroundStyle(.secondary)
            } else {
                VStack(spacing: 4) { ForEach(replies.prefix(5)) { reply in
                    let warm = !["bounce", "unsubscribe"].contains(reply.intent ?? "")
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(reply.from).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                            if let intent = reply.intent, !intent.isEmpty {
                                Text(intent).font(.system(size: 10, weight: .medium)).padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Capsule().fill(warm ? Dash.accent.opacity(0.14) : Color.primary.opacity(0.06))).foregroundStyle(warm ? Dash.accent : Color.secondary)
                            }
                            Spacer()
                        }
                        Text(reply.subject.isEmpty ? reply.snippet : reply.subject).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(hovered == reply.id ? 0.05 : 0)))
                    .overlay(alignment: .trailing) {
                        if hovered == reply.id, warm {
                            Button("Draft reply") { agent.ask(DashboardPrompts.reply(reply)) }
                                .buttonStyle(.plain)
                                .font(.system(size: 11, weight: .semibold))
                                .padding(.horizontal, 10).frame(height: 24)
                                .background(Capsule().fill(Dash.fill))
                                .foregroundStyle(.white)
                                .padding(.trailing, 6)
                                .transition(.opacity)
                        }
                    }
                    .onHover { hovered = $0 ? reply.id : (hovered == reply.id ? nil : hovered) }
                    .animation(.easeOut(duration: 0.12), value: hovered)
                } }
                // Lines the text up with the title; only the hover tile reaches past it.
                .padding(.horizontal, -6)
            }
        }
    }
}

private struct InvestorsCard: View {
    let data: DashboardData?

    var body: some View {
        DashCard(title: "Investors", icon: "chart.line.uptrend.xyaxis") {
            if let investors = data?.investors, investors.note == nil {
                HStack(spacing: 22) {
                    stat(investors.contacted, "contacted")
                    stat(investors.replied, "replied")
                    stat(investors.interested, "interested")
                    stat(investors.needsApproval, "need you")
                }
                ForEach(investors.recent.prefix(4)) { investor in
                    Button { if let url = URL(string: investor.url) { NSWorkspace.shared.open(url) } } label: {
                        HStack {
                            Text(investor.name).font(.system(size: 12, weight: .semibold))
                            Text(investor.firm).font(.system(size: 12)).foregroundStyle(.secondary)
                            Spacer()
                            Text(investor.status).font(.system(size: 11)).foregroundStyle(Dash.accent)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } else {
                Text(note).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var note: String {
        guard let note = data?.investors?.note else { return data?.investorsError ?? "Loading…" }
        return note.contains("NOTION_TOKEN") ? "Not connected yet. Add the Notion key to see your investor outreach here." : note
    }

    private func stat(_ value: Int, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(value)").font(.system(size: 22, weight: .bold, design: .rounded).monospacedDigit())
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}

/// Talk or type to Jarvis, with what it is doing and its last answer.
private struct TalkCard: View {
    @ObservedObject var agent: Agent
    @ObservedObject var tasks = JarvisTasks.shared
    @State private var text = ""
    @FocusState private var typing: Bool
    private static let quick = ["Plan my day", "What's waiting on me?", "Who replied today?", "Prep my next meeting"]

    var body: some View {
        DashCard(title: "Jarvis", icon: "flame.fill", trailing: agent.jarvisJobs > 0 ? "\(agent.jarvisJobs) working" : nil) {
            VStack(alignment: .leading, spacing: 8) {
                if let reply = agent.lastJarvisReply {
                    Text(reply.text).font(.system(size: 12)).lineLimit(6).textSelection(.enabled)
                        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Dash.card))
                }
                ForEach(Array(tasks.items.filter { $0.kind != .todo }.suffix(5).reversed())) { item in
                    HStack(spacing: 8) {
                        Image(systemName: icon(item)).font(.system(size: 10)).foregroundStyle(color(item)).frame(width: 14)
                        Text(item.title).font(.system(size: 12)).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
                if tasks.items.isEmpty && agent.lastJarvisReply == nil {
                    Text("Ask anything, or click the flame to talk.").font(.callout).foregroundStyle(.secondary)
                }
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: tasks.items)
            HStack(spacing: 8) {
                TextField("Ask Jarvis…  ⌘K", text: $text).textFieldStyle(.plain).font(.system(size: 13)).focused($typing).onSubmit(send)
                Button("") { typing = true }.keyboardShortcut("k", modifiers: .command).opacity(0).frame(width: 0)
                Button(action: send) {
                    Image(systemName: "arrow.up").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 24, height: 24).background(Circle().fill(text.isEmpty ? Color.secondary.opacity(0.4) : Brand.flame))
                }
                .buttonStyle(PressScale())
                .disabled(text.isEmpty)
            }
            .padding(.leading, 12).padding(.trailing, 5)
            .frame(height: 34)
            .background(Capsule().fill(Color.primary.opacity(0.05)))
            .overlay(Capsule().strokeBorder(typing ? Brand.flame.opacity(0.6) : Dash.hairline, lineWidth: typing ? 1.5 : 1))
            .animation(.easeOut(duration: 0.15), value: typing)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible())], spacing: 6) {
                ForEach(Self.quick, id: \.self) { prompt in
                    Button { agent.ask(prompt) } label: {
                        Text(prompt).font(.system(size: 11, weight: .medium)).lineLimit(1).minimumScaleFactor(0.85)
                            .padding(.horizontal, 8)
                            .frame(maxWidth: .infinity).frame(height: 26)
                            .background(Capsule().fill(Color.primary.opacity(0.05)))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(PressScale())
                }
            }
        }
    }

    private func send() {
        let task = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !task.isEmpty else { return }
        text = ""
        agent.ask(task)
    }

    private func icon(_ item: JarvisTasks.Item) -> String {
        switch item.state {
        case .working: return "ellipsis.circle.fill"
        case .done: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.circle.fill"
        case .waiting: return "pause.circle.fill"
        }
    }

    private func color(_ item: JarvisTasks.Item) -> Color {
        switch item.state {
        case .working: return Dash.accent
        case .done: return .green
        case .failed: return .red
        case .waiting: return .secondary
        }
    }
}

/// Jarvis's T3 threads on this Mac; click one to read where it is.
private struct ThreadsCard: View {
    @ObservedObject var store: DashboardStore

    var body: some View {
        DashCard(title: "Threads", icon: "bubble.left.and.text.bubble.right.fill", trailing: "T3 · home") {
            if store.threads.isEmpty {
                Text(store.threadsProblem ?? (store.loading ? "Loading…" : "No threads yet.")).font(.callout).foregroundStyle(.secondary).lineLimit(3)
            } else {
                // As tall as its rows; scrolls only when the window is too short for them.
                ViewThatFits(in: .vertical) {
                    rows
                    ScrollView { rows }.scrollIndicators(.never)
                }
            }
        }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(store.threads) { thread in
                VStack(alignment: .leading, spacing: 4) {
                    Button { store.read(thread) } label: {
                        HStack(spacing: 8) {
                            Circle().fill(dot(thread)).frame(width: 7, height: 7)
                            Text(thread.title).font(.system(size: 12)).lineLimit(1)
                            Spacer(minLength: 0)
                            Text(thread.needsInput ? "needs you" : thread.status).font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if store.openThread == thread.id, let text = store.threadText[thread.id] {
                        Text(text).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(8).textSelection(.enabled)
                            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Dash.card))
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
            }
        }
        .animation(.easeOut(duration: 0.2), value: store.openThread)
    }

    private func dot(_ thread: ThreadRow) -> Color {
        if thread.needsInput { return Dash.accent }
        if thread.status.lowercased() == "failed" { return .red }
        return ["running", "working", "starting"].contains(thread.status.lowercased()) ? .green : .secondary.opacity(0.5)
    }
}

/// What the dashboard's buttons ask Jarvis. Drafts only: Jarvis's own send rules still apply.
enum DashboardPrompts {
    static func reply(_ reply: DashboardData.Reply) -> String {
        var lines = ["Draft a reply to \(reply.from) in my voice. Don't send it: save it as a draft and show me."]
        if !reply.subject.isEmpty { lines.append("Subject: \(reply.subject)") }
        if !reply.snippet.isEmpty { lines.append("They wrote: \(reply.snippet.prefix(500))") }
        if let intent = reply.intent, !intent.isEmpty { lines.append("Marked as: \(intent). If they want a call, offer the user's booking times.") }
        return lines.joined(separator: "\n")
    }

    static func approval(_ item: DashboardData.Approval) -> String {
        "Walk me through this approval that's waiting on me (\(item.kind), id \(item.id)): \(item.summary). Show me exactly what would go out and what you recommend. Don't approve or send anything yourself."
    }
}

/// His to-dos: the ones Jarvis adds on its own and the ones from meetings. Check one off, or add one.
private struct TodosCard: View {
    @ObservedObject var tasks = JarvisTasks.shared
    @State private var draft = ""

    private var todos: [JarvisTasks.Item] {
        let all = tasks.items.filter { $0.kind == .todo }
        return all.filter { $0.state != .done } + all.filter { $0.state == .done }.prefix(3)
    }

    var body: some View {
        DashCard(title: "To-dos", icon: "checklist", trailing: openCount > 0 ? "\(openCount) open" : nil) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(todos.prefix(7)) { item in
                    Button { tasks.update(item.id, state: item.state == .done ? .waiting : .done) } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: item.state == .done ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(item.state == .done ? Brand.flame : .secondary)
                                .contentTransition(.symbolEffect(.replace))
                            Text(item.title).font(.system(size: 12)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                                .strikethrough(item.state == .done).foregroundStyle(item.state == .done ? .secondary : .primary)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if let warning = tasks.warning {
                    Label(warning, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                } else if todos.isEmpty {
                    Text("Nothing on your list.").font(.callout).foregroundStyle(.secondary)
                }
                TextField("Add a to-do", text: $draft).textFieldStyle(.plain).font(.system(size: 12))
                    .padding(.horizontal, 10).frame(height: 28)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
                    .onSubmit {
                        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !text.isEmpty else { return }
                        if tasks.add(.todo, text, state: .waiting) != nil { draft = "" }
                    }
            }
            .animation(.spring(response: 0.3, dampingFraction: 0.85), value: tasks.items.filter { $0.kind == .todo })
        }
    }

    private var openCount: Int { tasks.items.filter { $0.kind == .todo && $0.state != .done }.count }
}

/// A saved meeting transcript, for the dashboard's Recent meetings card.
struct MeetingFile: Equatable, Identifiable, Sendable {
    var id: String { url.path }
    let url: URL
    let title: String
    let date: Date?

    /// Title from the file's "# " heading, date from its yyyy-MM-dd-HHmm name.
    nonisolated static func parse(url: URL, head: String) -> MeetingFile {
        let name = url.deletingPathExtension().lastPathComponent
        let date = name.count >= 15 ? MeetingRecord.stampFormat.date(from: String(name.prefix(15))) : nil
        let heading = head.split(separator: "\n").first { $0.hasPrefix("# ") }.map { String($0.dropFirst(2)).trimmingCharacters(in: .whitespaces) }
        let fallback = name.count > 16 ? String(name.dropFirst(16)).replacingOccurrences(of: "-", with: " ").capitalized : "Meeting"
        return MeetingFile(url: url, title: heading.flatMap { $0.isEmpty ? nil : $0 } ?? fallback, date: date)
    }

    nonisolated static func recent(limit: Int = 4) -> [MeetingFile] {
        guard let folder = MeetingRecord.folder,
              let names = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return [] }
        return names.filter { $0.pathExtension == "md" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
            .prefix(limit)
            .map { url in
                let head = (try? FileHandle(forReadingFrom: url)).flatMap { handle in
                    defer { try? handle.close() }
                    // Lossy on purpose: the cut can land inside an accented letter or an emoji.
                    return try? handle.read(upToCount: 400).map { String(decoding: $0, as: UTF8.self) }
                } ?? ""
                return parse(url: url, head: head)
            }
    }
}

/// The last few meetings meeting mode saved; click one to open its notes and transcript.
private struct MeetingsCard: View {
    @ObservedObject var store: DashboardStore
    @State private var files: [MeetingFile] = []

    var body: some View {
        DashCard(title: "Recent meetings", icon: "person.2.wave.2.fill") {
            if files.isEmpty {
                Text("Meeting mode saves notes and action items here.").font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(files) { file in
                    Button { NSWorkspace.shared.open(file.url) } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(file.title).font(.system(size: 12)).lineLimit(1)
                            Spacer(minLength: 4)
                            if let date = file.date {
                                Text(date.formatted(.relative(presentation: .named))).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        // Again after each refresh, so a meeting that just ended shows up.
        .task(id: store.updated) { files = await Task.detached { MeetingFile.recent() }.value }
    }
}
