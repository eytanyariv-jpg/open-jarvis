import AppKit

/// Whether the desktop is on screen, and which apps are in front of it.
enum Desktop {
    static var finder: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
    }

    private struct Window {
        let number: Int, layer: Int, pid: pid_t, bounds: CGRect, alpha: Double
    }

    private static func windows() -> [Window] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { info in
            guard let number = info[kCGWindowNumber as String] as? Int, let layer = info[kCGWindowLayer as String] as? Int,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, let box = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: box) else { return nil }
            return Window(number: number, layer: layer, pid: pid, bounds: bounds, alpha: info[kCGWindowAlpha as String] as? Double ?? 1)
        }
    }

    /// Finder's icon layer is on screen in every Space but the ones of full screen apps.
    static func isShowing(on display: CGRect) -> Bool {
        guard let finder = finder?.processIdentifier else { return false }
        let iconLevel = Int(CGWindowLevelForKey(.desktopIconWindow))
        return windows().contains { $0.pid == finder && $0.layer == iconLevel && $0.bounds.intersects(display) }
    }

    /// Apps with a window over this display, not counting slivers and invisible ones.
    static func appsInFront(on display: CGRect) -> [NSRunningApplication] {
        let covering = windows().filter {
            let visible = $0.bounds.intersection(display)
            return $0.layer == 0 && $0.alpha > 0 && $0.pid != getpid() && visible.width > 60 && visible.height > 60
        }
        return Set(covering.map(\.pid)).compactMap(NSRunningApplication.init(processIdentifier:))
    }

    static func isClear(on display: CGRect) -> Bool { appsInFront(on: display).isEmpty && isShowing(on: display) }

    /// Differs between Spaces, so it tells when one has changed.
    static func windowNumbers() -> Set<Int> { Set(windows().filter { $0.layer <= 0 }.map(\.number)) }
}
