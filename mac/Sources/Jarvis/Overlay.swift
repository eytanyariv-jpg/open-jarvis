import AppKit
import SwiftUI

/// The Jarvis pointer that follows the mouse, the caption under it, and highlights.
/// None of these windows take clicks or focus, and screenshots leave them out.
@MainActor
final class Overlay {
    enum Mood { case offline, listening, hearing, working }

    private let pointerModel = PointerModel()
    /// Room around the pointer for the ripple, which spreads past it.
    private static let pointerMargin: CGFloat = 16
    private lazy var pointer = Self.panel(PointerView(model: pointerModel).padding(Self.pointerMargin),
                                          size: CGSize(width: 72 + 2 * Self.pointerMargin, height: 48 + 2 * Self.pointerMargin))
    private let captionModel = CaptionModel()
    private var caption: NSPanel?
    private var highlightPanel: NSPanel?
    private var timer: Timer?
    private var position: CGPoint?
    private var lastStep = 0.0
    private(set) var showsPointer = false
    private var hideCaptionTask: Task<Void, Never>?
    private var hideHighlightTask: Task<Void, Never>?

    var mood: Mood {
        get { pointerModel.mood }
        set { if pointerModel.mood != newValue { pointerModel.mood = newValue } }
    }

    /// Shown as a small badge by the pointer, so it's clear how Jarvis will treat what you say.
    var mode: Mode {
        get { pointerModel.mode }
        set { if pointerModel.mode != newValue { pointerModel.mode = newValue } }
    }

    /// Mic loudness, 0 to 1. Drawn only while the user is talking.
    var level: CGFloat = 0 {
        didSet { if mood == .hearing { pointerModel.level = level } }
    }

    /// Puts the pointer on screen. Only while a call is up.
    func show() {
        startFollowing()
        pointer.orderFrontRegardless()
        showsPointer = true
    }

    /// Takes the pointer away; a caption explaining why may stay.
    func hidePointer() {
        showsPointer = false
        pointer.orderOut(nil)
        if caption == nil { stopFollowing() }
    }

    func hide() {
        hideCaption()
        hideHighlight()
        hidePointer()
    }

    private func startFollowing() {
        guard timer == nil else { return }
        follow()
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.follow() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopFollowing() {
        timer?.invalidate()
        timer = nil
        position = nil
    }

    private func follow() {
        let mouse = NSEvent.mouseLocation
        let target = CGPoint(x: mouse.x + 8, y: mouse.y - 58)
        let current = position ?? target
        guard hypot(target.x - current.x, target.y - current.y) > 0.3 || position == nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let part = Self.catchUp(after: now - lastStep)
        lastStep = now
        let next = CGPoint(x: current.x + (target.x - current.x) * part, y: current.y + (target.y - current.y) * part)
        position = next
        pointer.setFrameOrigin(CGPoint(x: next.x - Self.pointerMargin, y: next.y - Self.pointerMargin))
        placeCaption()
    }

    /// How much of the distance to the mouse to cover. Goes by time, not by frames, or the pointer
    /// would fall behind whenever the Mac is busy and frames get dropped.
    static func catchUp(after seconds: Double) -> Double { 1 - exp(-min(max(seconds, 1 / 120), 0.2) / 0.025) }

    // MARK: Caption

    func showCaption(_ text: String, for seconds: Double? = nil) {
        hideCaptionTask?.cancel()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        startFollowing()
        captionModel.text = Self.tail(trimmed)
        let size = CaptionView.size(for: captionModel.text)
        let panel = caption ?? Self.panel(CaptionView(model: captionModel), size: size)
        panel.setContentSize(size)
        if caption == nil {
            caption = panel
            panel.alphaValue = 0
        }
        placeCaption()
        panel.orderFrontRegardless()
        Self.fade(panel, to: 1)
        if let seconds { hideCaption(after: seconds) }
    }

    func hideCaption(after seconds: Double = 0) {
        hideCaptionTask?.cancel()
        guard seconds > 0 else {
            if let caption { Self.fade(caption, to: 0) { caption.orderOut(nil) } }
            caption = nil
            if !showsPointer { stopFollowing() }
            return
        }
        hideCaptionTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
            guard !Task.isCancelled else { return }
            self?.hideCaption()
        }
    }

    /// Under the pointer, flipped or shifted where the screen ends.
    private func placeCaption() {
        guard let caption, let position else { return }
        let size = caption.frame.size
        let mouse = NSEvent.mouseLocation
        let area = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.visibleFrame ?? .zero
        var origin = CGPoint(x: position.x, y: position.y - size.height + 22)
        if origin.y < area.minY { origin.y = mouse.y + 6 }
        origin.x = max(area.minX, min(origin.x, area.maxX - size.width))
        caption.setFrameOrigin(origin)
    }

    /// Long replies scroll: keep the most recent words.
    static func tail(_ text: String, limit: Int = 280) -> String {
        guard text.count > limit else { return text }
        let end = text.suffix(limit)
        return "…" + (end.firstIndex(of: " ").map { String(end[end.index(after: $0)...]) } ?? String(end))
    }

    // MARK: Ripple

    /// A ring of flame where Jarvis clicks, so you can see what it touched. `point` is in global
    /// top-left points.
    func ripple(at point: CGPoint) {
        let size: CGFloat = 64
        let frame = Screen.toAppKit(CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size))
        let panel = Self.panel(RippleView(), size: frame.size)
        panel.setFrameOrigin(frame.origin)
        panel.orderFrontRegardless()
        Task {
            try? await Task.sleep(nanoseconds: 650_000_000)
            panel.orderOut(nil)
        }
    }

    // MARK: Highlight

    /// `rect` is in global top-left points.
    func highlight(_ rect: CGRect, label: String?) {
        hideHighlight()
        let frame = Screen.toAppKit(rect.insetBy(dx: -HighlightView.margin, dy: -HighlightView.margin))
        let panel = Self.panel(HighlightView(label: label), size: frame.size)
        panel.setFrameOrigin(frame.origin)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        Self.fade(panel, to: 1)
        highlightPanel = panel
        hideHighlightTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled else { return }
            self?.hideHighlight()
        }
    }

    func hideHighlight() {
        hideHighlightTask?.cancel()
        if let panel = highlightPanel { Self.fade(panel, to: 0) { panel.orderOut(nil) } }
        highlightPanel = nil
    }

    // MARK: Windows

    private static func fade(_ panel: NSPanel, to alpha: CGFloat, then done: (@MainActor () -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.18
            panel.animator().alphaValue = alpha
        }, completionHandler: { MainActor.assumeIsolated { done?() } })
    }

    private static func panel<V: View>(_ view: V, size: CGSize) -> NSPanel {
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = host
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        return panel
    }
}

// MARK: - Pointer

private final class PointerModel: ObservableObject {
    @Published var mood: Overlay.Mood = .offline
    @Published var level: CGFloat = 0
    @Published var mode = Settings.mode
}

private struct PointerView: View {
    @ObservedObject var model: PointerModel

    private var colors: [Color] {
        switch model.mood {
        case .offline: return [Color(white: 0.62), Color(white: 0.42)]
        case .listening: return [Brand.gold, Brand.flame]
        case .hearing: return [Color(red: 1.0, green: 0.92, blue: 0.62), Brand.gold]
        case .working: return [Brand.flame, Brand.ember]
        }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Halo(mood: model.mood, level: model.level, color: colors[1], mode: model.mode)
                .frame(width: 34, height: 34)
                .offset(x: 6, y: 2)
            PointerShape()
                .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(PointerShape().stroke(.white, style: StrokeStyle(lineWidth: 1.75, lineJoin: .round)))
                .frame(width: 19, height: 19)
                .shadow(color: .black.opacity(0.28), radius: 2.5, y: 1.5)
                .shadow(color: colors[1].opacity(model.mood == .offline ? 0 : 0.55), radius: 7)
                .offset(x: 14, y: 10)
            Group {
                if model.mood == .hearing { LevelBars(level: model.level) }
                if model.mood == .working { Flicker() }
            }
            .offset(x: 35, y: 23)
            .transition(.scale(scale: 0.4).combined(with: .opacity))
            if model.mode != .assist && model.mood != .offline {
                Image(systemName: model.mode.icon)
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 14, height: 14)
                    .background(Circle().fill(model.mode == .work ? Color.blue : Brand.gold))
                    .overlay(Circle().stroke(.white.opacity(0.9), lineWidth: 1))
                    .offset(x: 8, y: 26)
                    .transition(.scale(scale: 0.3).combined(with: .opacity))
            }
        }
        .frame(width: 72, height: 48, alignment: .topLeading)
        .animation(.spring(duration: 0.28), value: model.mood)
        .animation(.spring(duration: 0.35, bounce: 0.4), value: model.mode)
    }
}

private struct LevelBars: View {
    let level: CGFloat
    private let weights: [CGFloat] = [0.55, 1, 0.75, 0.45]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(weights.indices, id: \.self) { i in
                Capsule().fill(.white).frame(width: 2.5, height: 3 + 10 * level * weights[i])
            }
        }
        .frame(width: 24, height: 17)
        .background(Capsule().fill(.black.opacity(0.62)))
        .animation(.easeOut(duration: 0.1), value: level)
    }
}

/// The glow behind the pointer: it breathes while Jarvis listens, swells with your voice,
/// and turns into a spinning ember ring while it works. Only drawn while a call is up.
private struct Halo: View {
    let mood: Overlay.Mood
    let level: CGFloat
    let color: Color
    let mode: Mode
    @State private var ripple = false
    @State private var turning = false

    var body: some View {
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [color.opacity(0.55), color.opacity(0)], center: .center, startRadius: 0, endRadius: 17))
                .scaleEffect(scale)
                .opacity(mood == .offline ? 0 : 1)
                // No endless breathing: it kept the GPU busy while idle.
                .animation(mood == .hearing ? .easeOut(duration: 0.12) : .easeInOut(duration: 0.3), value: scale)
            // One ring that spreads out once when the mode changes.
            Circle()
                .stroke(color.opacity(ripple ? 0 : 0.7), lineWidth: ripple ? 0.5 : 2)
                .scaleEffect(ripple ? 1.9 : 0.6)
            if mood == .working, mode == .work {
                WorkKeys()
                    .transition(.opacity)
            } else if mood == .working, mode == .brainstorm {
                Sparks()
                    .transition(.opacity)
            } else if mood == .working {
                Circle()
                    .trim(from: 0, to: 0.62)
                    .stroke(AngularGradient(colors: [Brand.ember.opacity(0), Brand.flame, Brand.gold], center: .center),
                            style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                    .frame(width: 28, height: 28)
                    .rotationEffect(.degrees(turning ? 360 : 0))
                    .animation(.linear(duration: 1.1).repeatForever(autoreverses: false), value: turning)
                    .onAppear { turning = true }
                    .onDisappear { turning = false }
                    .transition(.opacity)
            }
        }
        .onChange(of: mode) { spread() }
        .onAppear { ripple = true }
    }

    private func spread() {
        ripple = false
        withAnimation(.easeOut(duration: 0.7)) { ripple = true }
    }

    private var scale: CGFloat {
        switch mood {
        case .offline: return 0.6
        case .listening: return 0.86
        case .hearing: return 0.9 + level * 0.7
        case .working: return 0.85
        }
    }
}

/// Work mode at work: four key caps above the pointer, clear of the badge and the flame, light up one after another, like typing.
/// Drawn only while a task runs.
private struct WorkKeys: View {
    @State private var step = 0
    private let timer = Timer.publish(every: 0.14, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            ForEach(0..<4, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(i == step % 4 ? Color(red: 0.45, green: 0.72, blue: 1) : .white.opacity(0.35))
                    .frame(width: 5, height: 5)
                    .scaleEffect(i == step % 4 ? 1.35 : 1)
                    .offset(y: -15)
                    .rotationEffect(.degrees(Double(i) * 40 - 60))
            }
        }
        .frame(width: 34, height: 34)
        .animation(.easeOut(duration: 0.12), value: step)
        .onReceive(timer) { _ in step += 1 }
    }
}

/// Plan mode at work: three sparks circle the pointer at different speeds, like ideas forming.
/// Drawn only while a task runs.
private struct Sparks: View {
    @State private var turning = false

    var body: some View {
        ZStack {
            spark(radius: 14, size: 4, duration: 1.4, color: Brand.gold)
            spark(radius: 10, size: 3, duration: 1.0, color: Brand.flame).rotationEffect(.degrees(120))
            spark(radius: 17, size: 2.5, duration: 1.9, color: Color(red: 1, green: 0.93, blue: 0.7)).rotationEffect(.degrees(240))
        }
        .frame(width: 34, height: 34)
        .onAppear { turning = true }
    }

    private func spark(radius: CGFloat, size: CGFloat, duration: Double, color: Color) -> some View {
        Circle().fill(color).frame(width: size, height: size)
            .shadow(color: color, radius: 3)
            .offset(y: -radius)
            .rotationEffect(.degrees(turning ? 360 : 0))
            .animation(.linear(duration: duration).repeatForever(autoreverses: false), value: turning)
    }
}

/// A small live flame next to the pointer while Jarvis is doing something.
private struct Flicker: View {
    @State private var high = false

    var body: some View {
        FlameShape()
            .fill(LinearGradient(colors: [Brand.gold, Brand.flame, Brand.ember], startPoint: .top, endPoint: .bottom))
            .overlay(FlameCoreShape().fill(Color(red: 1, green: 0.93, blue: 0.7)))
            .frame(width: 11, height: 14)
            .scaleEffect(x: high ? 0.92 : 1.06, y: high ? 1.12 : 0.9, anchor: .bottom)
            .rotationEffect(.degrees(high ? 4 : -4), anchor: .bottom)
            .animation(.easeInOut(duration: 0.32).repeatForever(autoreverses: true), value: high)
            .shadow(color: Brand.flame.opacity(0.9), radius: 4)
            .padding(3)
            .background(Circle().fill(.black.opacity(0.62)))
            .onAppear { high = true }
    }
}

private struct Spinner: View {
    let color: Color
    @State private var turning = false

    var body: some View {
        Circle()
            .trim(from: 0, to: 0.7)
            .stroke(.white, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .frame(width: 9, height: 9)
            .rotationEffect(.degrees(turning ? 360 : 0))
            .animation(.linear(duration: 0.8).repeatForever(autoreverses: false), value: turning)
            .padding(4)
            .background(Circle().fill(color))
            .onAppear { turning = true }
    }
}

// MARK: - Bubble

extension View {
    /// Dark in light mode too: these float over any app, and glass turns dark over a dark one
    /// while the text on it stays black.
    func bubble(cornerRadius: CGFloat) -> some View {
        background {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            shape.fill(Color(red: 0.12, green: 0.09, blue: 0.08).opacity(0.92))
                .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0.06)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
                .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
        }
        .environment(\.colorScheme, .dark)
    }
}

// MARK: - Caption

private final class CaptionModel: ObservableObject {
    @Published var text = ""
}

private struct CaptionView: View {
    @ObservedObject var model: CaptionModel

    /// Room around the bubble for its shadow.
    private static let margin: CGFloat = 14
    private static let padding = CGSize(width: 13, height: 9)
    private static let font = NSFont.systemFont(ofSize: 13, weight: .medium)

    /// Measured by hand: the window is sized to the text, so the text can't take its
    /// width from the window.
    static func size(for text: String) -> CGSize {
        let bounds = (text as NSString).boundingRect(with: CGSize(width: 290, height: CGFloat.infinity),
                                                     options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
        return CGSize(width: ceil(bounds.width) + 2 + 2 * (padding.width + margin),
                      height: ceil(bounds.height) + 2 + 2 * (padding.height + margin))
    }

    var body: some View {
        Text(model.text)
            .font(Font(Self.font))
            .foregroundStyle(.white)
            .contentTransition(.opacity)
            .animation(.easeOut(duration: 0.15), value: model.text)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.horizontal, Self.padding.width)
            .padding(.vertical, Self.padding.height)
            .bubble(cornerRadius: 15)
            .padding(Self.margin)
    }
}

// MARK: - Ripple

private struct RippleView: View {
    @State private var spread = false

    var body: some View {
        ZStack {
            Circle().strokeBorder(Brand.gradient, lineWidth: 3)
                .scaleEffect(spread ? 1 : 0.2)
                .opacity(spread ? 0 : 1)
            Circle().fill(Brand.gold.opacity(spread ? 0 : 0.6))
                .frame(width: 10, height: 10)
        }
        .shadow(color: Brand.flame.opacity(0.8), radius: 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { withAnimation(.easeOut(duration: 0.55)) { spread = true } }
    }
}

// MARK: - Highlight

private struct HighlightView: View {
    static let margin: CGFloat = 40
    let label: String?
    @State private var settled = false

    var body: some View {
        RoundedRectangle(cornerRadius: 11, style: .continuous)
            .strokeBorder(Brand.gradient, lineWidth: 3)
            .shadow(color: Brand.flame.opacity(0.8), radius: 9)
            .padding(Self.margin - 7)
            .scaleEffect(settled ? 1 : 1.12)
            .overlay(alignment: .top) {
                if let label, !label.isEmpty {
                    Text(label)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Brand.gradient).shadow(color: .black.opacity(0.3), radius: 4, y: 2))
                        .offset(y: 4)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear { withAnimation(.spring(duration: 0.45, bounce: 0.35)) { settled = true } }
    }
}
