import AppKit
import SwiftUI

/// Click-through effects that show Jarvis working on the real screen: a thin progress ribbon along
/// the top that moves one notch per tool step, numbered dots where it clicked, and a confetti burst
/// for wins. Each change animates once and then holds still, so nothing repaints while idle.
@MainActor
final class Immersion: ObservableObject {
    struct Dot: Identifiable, Equatable {
        let id = UUID()
        let number: Int
        /// Global screen point (AppKit, bottom-left origin).
        let point: CGPoint
    }

    struct Piece: Identifiable {
        let id = UUID()
        let start: CGPoint
        let end: CGPoint
        let color: Color
        let size: CGFloat
        let spin: Double
    }

    static let shared = Immersion()
    /// 0...1 while a task runs, nil when none does.
    @Published private(set) var progress: Double?
    @Published private(set) var dots: [Dot] = []
    @Published private(set) var confetti: [Piece] = []
    @Published private(set) var burst = false
    @Published private(set) var cheer: String?
    /// A step failed in the task now running: the ribbon turns red.
    @Published private(set) var failed = false
    /// The wake ripple from the menu bar flame: where (global AppKit point) and whether it has spread.
    @Published private(set) var ripple: CGPoint?
    @Published private(set) var rippleSpread = false
    private var steps = 0
    private var panel: NSPanel?
    private var screenFrame: CGRect = .zero
    private var dotsFade: Task<Void, Never>?

    /// Each step closes part of the remaining gap, so the bar always moves and never reaches the end early.
    nonisolated static func progress(afterSteps steps: Int) -> Double { min(0.92, 1 - pow(0.8, Double(steps))) }

    // MARK: Ribbon

    func taskStarted() {
        guard Settings.screenGlow else { return }
        steps = 0
        failed = false
        clearDots()
        ensurePanel()
        withAnimation(.easeOut(duration: 0.3)) { progress = 0.06 }
    }

    func step() {
        guard Settings.screenGlow else { return }
        if progress == nil { taskStarted() }
        steps += 1
        withAnimation(.easeOut(duration: 0.35)) { progress = max(progress ?? 0, Self.progress(afterSteps: steps)) }
    }

    func stepFailed() {
        guard progress != nil else { return }
        withAnimation(.easeOut(duration: 0.25)) { failed = true }
    }

    func taskFinished() {
        guard progress != nil else { return }
        withAnimation(.easeOut(duration: 0.25)) { progress = 1 }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 450_000_000)
            // The next task may have started its own bar by now.
            guard self?.progress == 1 else { return }
            withAnimation(.easeOut(duration: 0.3)) { self?.progress = nil }
            self?.failed = false
            self?.hideIfIdle()
        }
    }

    // MARK: Step trail

    /// A numbered dot where Jarvis just clicked (global top-left points, like Overlay.ripple);
    /// the trail fades ten seconds after the last one.
    func clicked(at topLeft: CGPoint) {
        guard Settings.screenGlow else { return }
        ensurePanel()
        let point = Screen.toAppKit(CGRect(origin: topLeft, size: .zero)).origin
        withAnimation(Motion.spring(0.3)) {
            dots.append(Dot(number: (dots.last?.number ?? 0) + 1, point: point))
            if dots.count > 9 { dots.removeFirst() }
        }
        dotsFade?.cancel()
        dotsFade = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled else { return }
            self?.clearDots()
        }
    }

    func clearDots() {
        dotsFade?.cancel()
        withAnimation(.easeOut(duration: 0.3)) { dots = [] }
        hideIfIdle()
    }

    /// From a global AppKit point to the overlay's top-left space.
    func local(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x - screenFrame.minX, y: screenFrame.maxY - point.y)
    }

    // MARK: Wake

    /// A ring of flame spreads once from the menu bar icon when Jarvis wakes up.
    func wake(from point: CGPoint) {
        guard Settings.screenGlow, !Motion.reduced else { return }
        ensurePanel()
        rippleSpread = false
        ripple = point
        withAnimation(.easeOut(duration: 0.6)) { rippleSpread = true }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 700_000_000)
            self?.ripple = nil
            self?.hideIfIdle()
        }
    }

    // MARK: Celebrate

    /// Confetti falls from the menu bar, with a short line in the middle of the screen. Plays once.
    func celebrate(_ text: String?) {
        ensurePanel()
        let size = screenFrame.size
        let colors: [Color] = [Brand.flame, Brand.gold, Brand.ember, .white, Color(red: 0.36, green: 0.64, blue: 1)]
        let count = Motion.reduced ? 0 : 70
        let pieces = (0..<count).map { _ in
            let x = CGFloat.random(in: 0.55...0.95) * size.width
            return Piece(start: CGPoint(x: x, y: -10),
                         end: CGPoint(x: x + .random(in: -260...260), y: .random(in: 0.45...1.05) * size.height),
                         color: colors.randomElement()!, size: .random(in: 5...10), spin: .random(in: -540...540))
        }
        confetti = pieces
        burst = false
        cheer = text
        Chimes.play(.celebrate)
        withAnimation(.easeOut(duration: 2.2)) { burst = true }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_400_000_000)
            withAnimation(.easeOut(duration: 0.4)) { self?.cheer = nil; self?.confetti = [] }
            try? await Task.sleep(nanoseconds: 500_000_000)
            self?.burst = false
            self?.hideIfIdle()
        }
    }

    // MARK: Window

    private func ensurePanel() {
        if let panel { panel.orderFrontRegardless(); return }
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        screenFrame = screen.frame
        let host = NSHostingView(rootView: ImmersionView(model: self))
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
        // Jarvis's own screenshots must not see its dots.
        panel.sharingType = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.setFrame(screen.frame, display: false)
        panel.orderFrontRegardless()
        self.panel = panel
    }

    private func hideIfIdle() {
        guard panel != nil, progress == nil, dots.isEmpty, confetti.isEmpty, cheer == nil, ripple == nil else { return }
        panel?.orderOut(nil)
        panel = nil
    }
}

private struct ImmersionView: View {
    @ObservedObject var model: Immersion

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                if let progress = model.progress {
                    ZStack(alignment: .leading) {
                        Rectangle().fill(Brand.flame.opacity(0.18))
                        Rectangle()
                            .fill(LinearGradient(colors: model.failed ? [.red, Brand.ember] : [Brand.ember, Brand.flame, Brand.gold], startPoint: .leading, endPoint: .trailing))
                            .frame(width: geo.size.width * progress)
                            .shadow(color: Brand.flame.opacity(0.7), radius: 4)
                    }
                    .frame(height: 3)
                    .transition(.opacity)
                }
                if let ripple = model.ripple {
                    let at = model.local(ripple)
                    Circle()
                        .strokeBorder(Brand.flame, lineWidth: model.rippleSpread ? 1 : 4)
                        .frame(width: model.rippleSpread ? 220 : 16, height: model.rippleSpread ? 220 : 16)
                        .opacity(model.rippleSpread ? 0 : 0.9)
                        .position(at)
                }
                ForEach(model.dots) { dot in
                    let at = model.local(dot.point)
                    Text("\(dot.number)")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(Brand.flame))
                        .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.5))
                        .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                        .position(x: at.x + 16, y: at.y - 16)
                        .transition(.scale.combined(with: .opacity))
                }
                ForEach(model.confetti) { piece in
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(piece.color)
                        .frame(width: piece.size, height: piece.size * 0.55)
                        .rotationEffect(.degrees(model.burst ? piece.spin : 0))
                        .position(model.burst ? piece.end : piece.start)
                        .opacity(model.burst ? 0 : 1)
                }
                if let cheer = model.cheer {
                    Text(cheer)
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 26)
                        .padding(.vertical, 14)
                        .background(Capsule().fill(.black.opacity(0.55)))
                        .overlay(Capsule().strokeBorder(Brand.flame.opacity(0.8), lineWidth: 1.5))
                        .position(x: geo.size.width / 2, y: geo.size.height * 0.4)
                        .transition(.scale(scale: 0.8).combined(with: .opacity))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
    }
}
