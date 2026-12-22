import AppKit
import SwiftUI

/// Jarvis's marker on the real screen: numbers, equations, arrows, circles and underlines drawn
/// over whatever is showing, like a teacher at a whiteboard. Click-through, so he keeps working;
/// it fades on its own after a while, or when cleared.
@MainActor
final class ScreenInk: ObservableObject {
    struct Mark: Identifiable, Equatable {
        enum Kind: String { case text, arrow, line, circle, box, underline }
        let id = UUID()
        var kind: Kind
        /// In the ink window's own top-left points.
        var from: CGPoint
        var to: CGPoint
        var text: String?
        var size: CGFloat
        var color: Color
    }

    static let shared = ScreenInk()
    @Published private(set) var marks: [Mark] = []
    private var panel: NSPanel?
    private var display = CGRect.zero
    private var fade: Task<Void, Never>?

    static let colors: [String: Color] = [
        "orange": Brand.flame, "red": Color(red: 0.95, green: 0.3, blue: 0.27), "blue": Color(red: 0.25, green: 0.6, blue: 1),
        "green": Color(red: 0.2, green: 0.8, blue: 0.45), "white": .white, "black": Color(white: 0.08), "yellow": Color(red: 1, green: 0.84, blue: 0.2),
    ]

    /// `bounds` is the display the points are on, in global top-left points; points are global too.
    func draw(_ new: [Mark], on bounds: CGRect, clearFirst: Bool) {
        if display != bounds || panel == nil { show(on: bounds) }
        let local = new.map { mark -> Mark in
            var mark = mark
            mark.from = CGPoint(x: mark.from.x - bounds.minX, y: mark.from.y - bounds.minY)
            mark.to = CGPoint(x: mark.to.x - bounds.minX, y: mark.to.y - bounds.minY)
            return mark
        }
        if clearFirst { marks = [] }
        marks += local
        if marks.count > 80 { marks.removeFirst(marks.count - 80) }
        panel?.orderFrontRegardless()
        fade?.cancel()
        // Leaves the screen to him after a couple of minutes without new marks.
        fade = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000_000)
            guard !Task.isCancelled else { return }
            self?.clear()
        }
    }

    func clear() {
        fade?.cancel()
        withAnimation(.easeOut(duration: 0.25)) { marks = [] }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            if self?.marks.isEmpty == true { self?.panel?.orderOut(nil) }
        }
    }

    private func show(on bounds: CGRect) {
        panel?.orderOut(nil)
        display = bounds
        let frame = Screen.toAppKit(bounds)
        let host = NSHostingView(rootView: InkView(ink: self))
        host.sizingOptions = []
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = host
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.setFrame(frame, display: false)
        self.panel = panel
    }
}

private struct InkView: View {
    @ObservedObject var ink: ScreenInk

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(ink.marks) { mark in
                MarkView(mark: mark).transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }
}

private struct MarkView: View {
    let mark: ScreenInk.Mark
    @State private var progress: CGFloat = 0
    @State private var letters = 0

    var body: some View {
        Group {
            if mark.kind == .text, let text = mark.text {
                // Written out letter by letter, like a marker on a board.
                Text(String(text.prefix(letters)))
                    .font(.system(size: mark.size, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(mark.color)
                    .shadow(color: .black.opacity(0.55), radius: 2, y: 1)
                    .fixedSize()
                    .position(x: mark.from.x, y: mark.from.y)
                    .task {
                        for count in 0...text.count {
                            letters = count
                            try? await Task.sleep(nanoseconds: 28_000_000)
                        }
                    }
            } else {
                InkShape(mark: mark)
                    .trim(from: 0, to: progress)
                    .stroke(mark.color, style: StrokeStyle(lineWidth: max(3, mark.size / 8), lineCap: .round, lineJoin: .round))
                    .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                    .onAppear { withAnimation(.easeInOut(duration: 0.45)) { progress = 1 } }
            }
        }
    }
}

private struct InkShape: Shape {
    let mark: ScreenInk.Mark

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let a = mark.from, b = mark.to
        switch mark.kind {
        case .line, .underline:
            path.move(to: a)
            // A marker line bows a little.
            path.addQuadCurve(to: b, control: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 + (mark.kind == .underline ? 3 : 0)))
        case .arrow:
            path.move(to: a)
            path.addLine(to: b)
            let angle = atan2(b.y - a.y, b.x - a.x)
            let head = max(12, mark.size / 2)
            for side in [-0.45, 0.45] {
                path.move(to: b)
                path.addLine(to: CGPoint(x: b.x - head * cos(angle + side), y: b.y - head * sin(angle + side)))
            }
        case .circle:
            // Hand drawn: starts at the top and overlaps a touch past where it began.
            let box = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
            let center = CGPoint(x: box.midX, y: box.midY)
            let steps = 64
            for i in 0...steps {
                let t: Double = -Double.pi / 2 + Double(i) / Double(steps) * 2.12 * Double.pi
                let wobble: Double = 1 + 0.03 * sin(Double(i) / 5)
                let x: CGFloat = center.x + box.width / 2 * CGFloat(wobble * cos(t))
                let y: CGFloat = center.y + box.height / 2 * CGFloat(wobble * sin(t))
                let point = CGPoint(x: x, y: y)
                i == 0 ? path.move(to: point) : path.addLine(to: point)
            }
        case .box:
            path.addRoundedRect(in: CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y)),
                                cornerSize: CGSize(width: 8, height: 8))
        case .text:
            break
        }
        return path
    }
}
