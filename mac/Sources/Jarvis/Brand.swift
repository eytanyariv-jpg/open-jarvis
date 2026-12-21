import AppKit
import SwiftUI

/// The pieces that make Jarvis look like one product: its flame colors, its pointer, its glass.
enum Brand {
    /// Deep red at the base of the flame.
    static let ember = Color(red: 0.86, green: 0.21, blue: 0.13)
    /// Orange, the main accent.
    static let flame = Color(red: 0.97, green: 0.45, blue: 0.13)
    /// The bright tip.
    static let gold = Color(red: 1.0, green: 0.76, blue: 0.29)
    static let gradient = LinearGradient(colors: [gold, flame, ember], startPoint: .topLeading, endPoint: .bottomTrailing)
}

/// The Jarvis pointer. Same shape on screen and in the command bar.
struct PointerShape: Shape {
    func path(in rect: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height)
        }
        // tip, right wing, notch, bottom wing
        let points = [p(0, 0), p(1, 0.37), p(0.53, 0.53), p(0.37, 1)]
        let radii: [CGFloat] = [0.10, 0.09, 0.07, 0.09].map { $0 * min(rect.width, rect.height) }
        var path = Path()
        path.move(to: CGPoint(x: (points[3].x + points[0].x) / 2, y: (points[3].y + points[0].y) / 2))
        for i in 0..<4 { path.addArc(tangent1End: points[i], tangent2End: points[(i + 1) % 4], radius: radii[i]) }
        path.closeSubpath()
        return path
    }
}

/// A flame, for the menu bar and the app icon. Pointed tip at the top, round belly below.
struct FlameShape: Shape {
    func path(in rect: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height)
        }
        var path = Path()
        path.move(to: p(0.56, 0))
        // Right side: out over the shoulder, down into the belly.
        path.addCurve(to: p(0.92, 0.62), control1: p(0.70, 0.22), control2: p(0.95, 0.36))
        path.addCurve(to: p(0.50, 1), control1: p(0.90, 0.85), control2: p(0.72, 1))
        // Left side, with a small lick of flame halfway up.
        path.addCurve(to: p(0.08, 0.62), control1: p(0.28, 1), control2: p(0.08, 0.85))
        path.addCurve(to: p(0.24, 0.30), control1: p(0.08, 0.48), control2: p(0.14, 0.38))
        path.addCurve(to: p(0.34, 0.50), control1: p(0.24, 0.40), control2: p(0.28, 0.47))
        path.addCurve(to: p(0.56, 0), control1: p(0.34, 0.28), control2: p(0.46, 0.12))
        path.closeSubpath()
        return path
    }
}

/// The hollow at the flame's heart, cut out of the menu bar icon and lit in the app icon.
struct FlameCoreShape: Shape {
    func path(in rect: CGRect) -> Path {
        FlameShape().path(in: CGRect(x: rect.minX + rect.width * 0.32, y: rect.minY + rect.height * 0.52,
                                     width: rect.width * 0.36, height: rect.height * 0.40))
    }
}
