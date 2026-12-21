import AppKit

/// A click that would land on another app's window than the one in front. Alone it is seen on the
/// next screenshot. In a batch it brings that window forward, and every click after it goes there.
enum StrayClick {
    struct Window { let pid: pid_t, layer: Int, frame: CGRect }

    private static let clicks: Set<String> = ["click", "double_click", "triple_click", "right_click"]

    static func applies(to call: ToolCall, in batch: [ToolCall]) -> Bool {
        clicks.contains(call.name) && batch.filter { clicks.contains($0.name) }.count > 1
    }

    /// The other app under the point, or nil when the click is fine. Menus, the Dock and the
    /// desktop belong to nobody's window; `own` is Jarvis, whose overlays let clicks through.
    static func owner(at point: CGPoint, front: pid_t, own: pid_t, windows: [Window]) -> pid_t? {
        guard let top = windows.first(where: { $0.pid != own && $0.frame.contains(point) }), top.layer == 0, top.pid != front else { return nil }
        return top.pid
    }

    /// macOS's own permission and password prompts. Only he may answer them, never Jarvis.
    static let promptOwners: Set<String> = ["UserNotificationCenter", "SecurityAgent", "universalAccessAuthWarn",
                                            "CoreServicesUIAgent", "tccd", "coreautha", "LocalAuthenticationRemoteService"]

    /// The name of the system prompt under the point, if any, whatever its layer.
    static func prompt(at point: CGPoint, own: pid_t, windows: [Window], name: (pid_t) -> String?) -> String? {
        guard let top = windows.first(where: { $0.pid != own && $0.frame.contains(point) }),
              let owner = name(top.pid), promptOwners.contains(owner) else { return nil }
        return owner
    }

    /// What is on screen, front to back.
    static func windows() -> [Window] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { info in
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, let layer = info[kCGWindowLayer as String] as? Int,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds),
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.05 else { return nil }
            return Window(pid: pid, layer: layer, frame: frame)
        }
    }
}
