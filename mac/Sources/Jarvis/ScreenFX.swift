import AppKit
import SwiftUI

/// Effects on the real screen, click-through: a glow at the screen's edges in the color of the
/// mode, which changes the moment the mode does, and ideas that burst out onto the screen while
/// Jarvis brainstorms. Every animation runs once and then holds still, so nothing repaints idly.
@MainActor
final class ScreenFX: ObservableObject {
    struct Idea: Identifiable, Equatable {
        let id = UUID()
        var text: String
        /// Where it settles, 0...1 of the screen.
        var spot: CGPoint
        var order: Int
    }

    static let shared = ScreenFX()
    @Published private(set) var auraMode: Mode?
    @Published private(set) var working = false
    /// Bumped on every mode change, so the edge sweep runs once.
    @Published private(set) var sweep = 0
    @Published private(set) var center: String?
    @Published private(set) var ideas: [Idea] = []
    private var panel: NSPanel?
    private var fade: Task<Void, Never>?

    static func color(_ mode: Mode) -> Color {
        switch mode {
        case .work: return Color(red: 0.36, green: 0.64, blue: 1)
        case .brainstorm: return Brand.gold
        case .study: return Color(red: 0.32, green: 0.85, blue: 0.55)
        case .assist: return Brand.flame
        }
    }

    /// While a call is up: the edges glow in the mode's color, brighter while Jarvis works.
    func aura(_ mode: Mode?, working: Bool) {
        guard Settings.screenGlow || mode == nil else { return aura(nil, working: false) }
        if mode != nil, panel == nil { show() }
        if mode != auraMode {
            if mode != nil, auraMode != nil { sweep += 1 }
            withAnimation(.easeInOut(duration: 0.5)) { auraMode = mode }
        }
        if working != self.working { withAnimation(.easeInOut(duration: 0.35)) { self.working = working } }
        hideIfIdle()
    }

    /// More than this can't stay clear of each other on a laptop screen.
    nonisolated static let maxIdeas = 12

    /// Brainstorm ideas burst out of the middle onto the screen and settle around it. False when
    /// he turned Screen glow off, which covers these too.
    @discardableResult
    func burst(center: String?, ideas texts: [String], add: Bool) -> Bool {
        guard Settings.screenGlow else { return false }
        if panel == nil { show() }
        let new = texts.prefix(Self.maxIdeas).enumerated().map { Idea(text: $1, spot: .zero, order: $0) }
        // Everything up moves to make room, or new ideas would land on old ones.
        var all = Array(((add ? ideas : []) + new).suffix(Self.maxIdeas))
        for i in all.indices { all[i].spot = Self.spot(i, of: all.count) }
        withAnimation(.spring(response: 0.7, dampingFraction: 0.72)) {
            if !add || center != nil { self.center = center }
            ideas = all
        }
        panel?.orderFrontRegardless()
        fade?.cancel()
        fade = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000_000)
            guard !Task.isCancelled else { return }
            self?.clearIdeas()
        }
        return true
    }

    func clearIdeas() {
        fade?.cancel()
        withAnimation(.easeOut(duration: 0.35)) { ideas = []; center = nil }
        hideIfIdle()
    }

    /// Ideas sit on an ellipse around the center, starting at the top, clear of the middle.
    nonisolated static func spot(_ i: Int, of count: Int) -> CGPoint {
        let angle = -Double.pi / 2 + 2 * Double.pi * Double(i) / Double(max(count, 1))
        let ring = i % 2 == 0 ? 1.0 : 0.82
        return CGPoint(x: 0.5 + 0.34 * ring * cos(angle), y: 0.5 + 0.32 * ring * sin(angle))
    }

    private func hideIfIdle() {
        guard panel != nil, auraMode == nil, ideas.isEmpty else { return }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard let self, self.auraMode == nil, self.ideas.isEmpty else { return }
            self.panel?.orderOut(nil)
            self.panel = nil
        }
    }

    private func show() {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        let host = NSHostingView(rootView: FXView(fx: self))
        host.sizingOptions = []
        let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = host
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.setFrame(screen.frame, display: false)
        panel.orderFrontRegardless()
        self.panel = panel
    }
}

private struct FXView: View {
    @ObservedObject var fx: ScreenFX

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if let mode = fx.auraMode {
                    Aura(color: ScreenFX.color(mode), working: fx.working, sweep: fx.sweep)
                        .transition(.opacity)
                }
                if !fx.ideas.isEmpty || fx.center != nil {
                    IdeaWeb(center: fx.center, ideas: fx.ideas, size: geo.size)
                        .transition(.opacity)
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

/// A soft band of light around the screen's edge, and a bright streak that runs around it once
/// when the mode changes.
private struct Aura: View {
    let color: Color
    let working: Bool
    let sweep: Int
    @State private var run: CGFloat = 1

    var body: some View {
        ZStack {
            // A crisp line keeps the color clean; the glow alone turns muddy on dark windows.
            Rectangle()
                .stroke(color.opacity(working ? 0.75 : 0.5), lineWidth: working ? 22 : 14)
                .blur(radius: working ? 12 : 9)
            Rectangle()
                .strokeBorder(color.opacity(working ? 0.95 : 0.7), lineWidth: working ? 2.5 : 1.5)
            Rectangle()
                .trim(from: max(0, run - 0.18), to: run)
                .stroke(LinearGradient(colors: [color.opacity(0), color, .white.opacity(0.9)], startPoint: .leading, endPoint: .trailing),
                        style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .blur(radius: 1.5)
                .shadow(color: color, radius: 8)
                .opacity(run < 1 ? 1 : 0)
        }
        .onChange(of: sweep) {
            run = 0
            withAnimation(.easeInOut(duration: 1.1)) { run = 1 }
        }
    }
}

/// The center topic as a glowing node, ideas as cards that fly out from it, threads between them.
private struct IdeaWeb: View {
    let center: String?
    let ideas: [ScreenFX.Idea]
    let size: CGSize

    var body: some View {
        let middle = CGPoint(x: size.width / 2, y: size.height / 2)
        ZStack {
            ForEach(ideas) { idea in
                Thread(from: middle, to: CGPoint(x: idea.spot.x * size.width, y: idea.spot.y * size.height), delay: Double(idea.order) * 0.09)
            }
            if let center {
                Text(center)
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20).padding(.vertical, 12)
                    .background(Capsule().fill(Brand.flame.opacity(0.92)))
                    .shadow(color: Brand.gold.opacity(0.9), radius: 18)
                    .position(middle)
                    .transition(.scale(scale: 0.2).combined(with: .opacity))
            }
            ForEach(ideas) { idea in
                IdeaCard(idea: idea, middle: middle, target: CGPoint(x: idea.spot.x * size.width, y: idea.spot.y * size.height))
            }
        }
    }
}

private struct Thread: View {
    let from: CGPoint
    let to: CGPoint
    let delay: Double
    @State private var drawn: CGFloat = 0

    var body: some View {
        Curve(from: from, to: to)
            .trim(from: 0, to: drawn)
            .stroke(Brand.gold.opacity(0.85), style: StrokeStyle(lineWidth: 1.8, lineCap: .round, dash: [5, 5]))
            .onAppear { withAnimation(.easeOut(duration: 0.7).delay(delay)) { drawn = 1 } }
    }

    /// A shape, so its end travels with the card when the ideas make room.
    private struct Curve: Shape {
        let from: CGPoint
        var to: CGPoint
        var animatableData: CGPoint.AnimatableData {
            get { to.animatableData }
            set { to.animatableData = newValue }
        }

        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: from)
            let bend = CGPoint(x: (from.x + to.x) / 2 + (to.y - from.y) * 0.12, y: (from.y + to.y) / 2 - (to.x - from.x) * 0.12)
            path.addQuadCurve(to: to, control: bend)
            return path
        }
    }
}

private struct IdeaCard: View {
    let idea: ScreenFX.Idea
    let middle: CGPoint
    let target: CGPoint
    @State private var out = false

    /// As wide as its words, up to 220; a maximum width alone stretches every card to it.
    private var width: CGFloat {
        let font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        return min(220, ceil((idea.text as NSString).size(withAttributes: [.font: font]).width) + 6)
    }

    var body: some View {
        Text(idea.text)
            .font(.system(size: 15, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .frame(width: width)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(white: 0.09).opacity(0.88)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Brand.gold.opacity(0.7), lineWidth: 1))
            .shadow(color: Brand.flame.opacity(0.45), radius: 12)
            .scaleEffect(out ? 1 : 0.3)
            .opacity(out ? 1 : 0)
            .position(out ? target : middle)
            .onAppear {
                withAnimation(.spring(response: 0.75, dampingFraction: 0.68).delay(Double(idea.order) * 0.09)) { out = true }
            }
    }
}
