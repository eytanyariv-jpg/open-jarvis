import AppKit
import ScreenCaptureKit
import Vision

/// A screenshot plus the display area it covers, in global top-left points
/// (the space CGEvent and the Accessibility API use).
struct Frame {
    let bounds: CGRect
    let image: CGImage

    func jpeg() throws -> Data {
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.75]) else {
            throw ActionError("Couldn't encode the screenshot")
        }
        return data
    }

    /// A tiny gray version, to tell whether the screen changed since another frame.
    var fingerprint: [UInt8] { Self.fingerprint(of: image) }

    static func fingerprint(of image: CGImage) -> [UInt8] {
        let width = 48, height = 30
        var pixels = [UInt8](repeating: 0, count: width * height)
        pixels.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            context?.interpolationQuality = .medium
            context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return pixels
    }

    /// True when any part of the picture moved noticeably. A blinking caret or clock doesn't count.
    static func changed(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count else { return true }
        return zip(a, b).filter { abs(Int($0) - Int($1)) > 10 }.count >= 4
    }

    /// Text on screen with its position, read on this Mac. For apps that expose no controls.
    func readText() -> [ScreenElement] {
        let request = VNRecognizeTextRequest()
        request.automaticallyDetectsLanguage = true
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).prefix(80).compactMap { result in
            guard let text = result.topCandidates(1).first?.string else { return nil }
            let box = result.boundingBox // 0...1, from the bottom left
            return ScreenElement(role: "Text", label: String(text.prefix(60)),
                                 x: Int(box.midX * Screen.normalizedMax), y: Int((1 - box.midY) * Screen.normalizedMax))
        }
    }
}

/// Decides when the screen has finished reacting to an action, so a fast app isn't kept
/// waiting as long as a slow one.
struct Settling {
    /// How long the picture has to hold still once it has changed.
    let quiet: Double
    /// When to stop waiting either way: something keeps moving, or nothing ever did.
    let limit: Double
    private let before: [UInt8]
    private var last: [UInt8]
    private var lastChange = 0.0
    private var reacted = false

    init(quiet: Double, limit: Double, before: [UInt8]) {
        (self.quiet, self.limit, self.before, last) = (quiet, limit, before, before)
    }

    /// `time` counts from the end of the action.
    mutating func isDone(_ glimpse: [UInt8], at time: Double) -> Bool {
        if Frame.changed(glimpse, last) { (last, lastChange) = (glimpse, time) }
        if Frame.changed(glimpse, before) { reacted = true }
        return time >= limit || (reacted && time - lastChange >= quiet)
    }
}

enum Screen {
    /// Coordinates exchanged with the model run 0...999 on both axes.
    static let normalizedMax: CGFloat = 999

    static var pointer: CGPoint { CGEvent(source: nil)?.location ?? .zero }

    static func displays() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &ids, &count)
        return Array(ids.prefix(Int(count)))
    }

    static func displayUnderPointer() -> CGDirectDisplayID {
        let point = pointer
        return displays().first { CGDisplayBounds($0).contains(point) } ?? CGMainDisplayID()
    }

    /// A display without Jarvis's own windows.
    static func capture(_ display: CGDirectDisplayID = displayUnderPointer()) async throws -> Frame {
        Frame(bounds: CGDisplayBounds(display), image: try await picture(of: display, maxSide: 1536, showsCursor: true))
    }

    /// A cheap, tiny look at the display the pointer is on, to notice changes.
    static func glimpse() async -> [UInt8]? {
        (try? await picture(of: displayUnderPointer(), maxSide: 192, showsCursor: false)).map(Frame.fingerprint(of:))
    }

    /// One part of a display, or all of it, in full quality. `area` is in global top-left points.
    static func still(of display: CGDirectDisplayID, area: CGRect) async throws -> CGImage {
        try await picture(of: display, area: area, maxSide: .infinity, showsCursor: false)
    }

    /// What to leave out of a picture. Looking it up takes 30 to 50 ms, half as long as the
    /// picture itself, so it is kept until the display changes.
    @MainActor private static var filters: [CGDirectDisplayID: (filter: SCContentFilter, bounds: CGRect)] = [:]

    @MainActor private static func picture(of display: CGDirectDisplayID, area: CGRect? = nil, maxSide: CGFloat, showsCursor: Bool) async throws -> CGImage {
        let bounds = CGDisplayBounds(display), area = area ?? bounds
        func take(_ filter: SCContentFilter) async throws -> CGImage {
            let scale = min(CGFloat(filter.pointPixelScale), maxSide / max(area.width, area.height))
            let config = SCStreamConfiguration()
            config.sourceRect = area.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
            config.width = Int(area.width * scale)
            config.height = Int(area.height * scale)
            config.showsCursor = showsCursor
            return try await deadline(3) { try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) }
        }
        if let kept = filters[display], kept.bounds == bounds, let image = try? await take(kept.filter) { return image }

        filters[display] = nil
        let content = try await deadline(3) { try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) }
        guard let shareable = content.displays.first(where: { $0.displayID == display }) else { throw ActionError("No display to capture") }
        let own = content.applications.filter { $0.processID == getpid() }
        let filter = SCContentFilter(display: shareable, excludingApplications: own, exceptingWindows: [])
        // Without a window on screen Jarvis isn't listed, and one opened later would show up.
        if !own.isEmpty { filters[display] = (filter, bounds) }
        return try await take(filter)
    }

    /// macOS can leave a capture unanswered for minutes on a busy Mac. Jarvis waits at most this
    /// long and carries on with an error; a late answer is dropped.
    @MainActor static func deadline<T>(_ seconds: Double, _ work: @escaping @MainActor () async throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            var finished = false
            Task { @MainActor in
                do {
                    let value = try await work()
                    if !finished { finished = true; continuation.resume(returning: value) }
                } catch {
                    if !finished { finished = true; continuation.resume(throwing: error) }
                }
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
                if !finished { finished = true; continuation.resume(throwing: ActionError("The screen didn't answer in time. Try again.")) }
            }
        }
    }

    static func toScreen(x: Double, y: Double, in bounds: CGRect) -> CGPoint {
        let nx = min(max(CGFloat(x), 0), normalizedMax) / normalizedMax
        let ny = min(max(CGFloat(y), 0), normalizedMax) / normalizedMax
        return CGPoint(x: bounds.minX + (nx * (bounds.width - 1)).rounded(),
                       y: bounds.minY + (ny * (bounds.height - 1)).rounded())
    }

    /// The very corner of a screen can be set to open Quick Note, Mission Control and the like.
    /// A few points further in is still on anything that sits there.
    static func avoidingHotCorner(_ point: CGPoint, in bounds: CGRect) -> CGPoint {
        let margin: CGFloat = 5
        let inner = bounds.insetBy(dx: margin, dy: margin)
        let x = min(max(point.x, inner.minX), inner.maxX - 1), y = min(max(point.y, inner.minY), inner.maxY - 1)
        // Along an edge the pointer may go all the way: that is how a hidden Dock or menu bar comes up.
        return x != point.x && y != point.y ? CGPoint(x: x, y: y) : point
    }

    static func toNormalized(_ point: CGPoint, in bounds: CGRect) -> (x: Int, y: Int) {
        (Int(((point.x - bounds.minX) / (bounds.width - 1) * normalizedMax).rounded()),
         Int(((point.y - bounds.minY) / (bounds.height - 1) * normalizedMax).rounded()))
    }

    /// Global top-left points to AppKit's bottom-left space.
    static func toAppKit(_ rect: CGRect) -> CGRect {
        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
        return CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }
}

struct ActionError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
