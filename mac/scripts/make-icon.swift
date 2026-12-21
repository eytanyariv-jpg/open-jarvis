// Draws the app icon. Run through scripts/make-icon.sh.
import AppKit
import SwiftUI

struct Icon: View {
    private let tile = RoundedRectangle(cornerRadius: 186, style: .continuous)

    var body: some View {
        ZStack {
            // Night sky warming toward the fire.
            LinearGradient(colors: [Color(red: 0.10, green: 0.07, blue: 0.07), Color(red: 0.05, green: 0.04, blue: 0.04)],
                           startPoint: .top, endPoint: .bottom)
            Circle().fill(Brand.ember).frame(width: 760, height: 760).blur(radius: 140).offset(y: 170).opacity(0.75)
            Circle().fill(Brand.gold).frame(width: 360, height: 360).blur(radius: 110).offset(y: 120).opacity(0.55)
            FlameShape()
                .fill(LinearGradient(colors: [Brand.gold, Brand.flame, Brand.ember], startPoint: .top, endPoint: .bottom))
                .frame(width: 430, height: 580)
                .shadow(color: Brand.flame.opacity(0.9), radius: 70)
                .offset(y: 10)
            FlameCoreShape()
                .fill(LinearGradient(colors: [.white, Color(red: 1, green: 0.90, blue: 0.62)], startPoint: .top, endPoint: .bottom))
                .frame(width: 430, height: 580)
                .shadow(color: .white.opacity(0.7), radius: 24)
                .offset(y: 10)
        }
        .frame(width: 824, height: 824)
        .clipShape(tile)
        .overlay(tile.strokeBorder(LinearGradient(colors: [.white.opacity(0.30), .white.opacity(0.04)], startPoint: .top, endPoint: .bottom), lineWidth: 3))
        .shadow(color: .black.opacity(0.35), radius: 18, y: 12)
        .frame(width: 1024, height: 1024)
    }
}

@main struct MakeIcon {
    @MainActor static func main() throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let renderer = ImageRenderer(content: Icon())
                renderer.scale = CGFloat(points * scale) / 1024
                let image = NSBitmapImageRep(cgImage: renderer.cgImage!)
                let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
                try image.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name))
            }
        }
    }
}
