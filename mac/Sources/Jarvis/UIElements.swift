import AppKit
import ApplicationServices

/// Something on screen with its exact center, on the model's 0-999 scale.
struct ScreenElement: Sendable, Equatable {
    let role: String
    let label: String
    let x: Int
    let y: Int

    /// Compact, because up to a hundred of these go out after every action.
    var line: String { "\(role) \"\(label)\" @\(x),\(y)" }
}

/// Reads the front app's controls through Accessibility, with exact positions. The model
/// can tell what a screenshot in a tool result shows, but not where things are in it.
enum UIElements {
    private static let maxElements = 100
    private static let timeBudget: TimeInterval = 1.5
    private static let interesting: Set<String> = [
        "AXButton", "AXLink", "AXTextField", "AXTextArea", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton",
        "AXComboBox", "AXMenuItem", "AXMenuBarItem", "AXTab", "AXSlider", "AXDisclosureTriangle", "AXSearchField",
        "AXRow", "AXCell", "AXImage", "AXStaticText",
    ]
    private static let attributes = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute,
        kAXValueAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute, kAXSelectedAttribute,
    ] as [String]

    /// How long an app may take to answer one question. Set on the system-wide element it counts
    /// for all of them; set on an app it would leave its controls at the default of 6 seconds.
    private static let limitWaiting: Void = { _ = AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.5) }()

    private static func application(_ pid: pid_t) -> AXUIElement {
        limitWaiting
        return AXUIElementCreateApplication(pid)
    }

    /// Only what can be seen and clicked: anything scrolled out of view is left out, along with
    /// everything in it. Blocking; call off the main thread.
    static func read(pid: pid_t, in bounds: CGRect) -> [ScreenElement] {
        let app = application(pid)
        // Electron apps only build their accessibility tree when asked.
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        let focused: AXUIElement? = attribute(kAXFocusedWindowAttribute, of: app)

        let deadline = Date().addingTimeInterval(timeBudget)
        // Each with the part of the screen it can show up in.
        var queue = [(element: app, area: bounds)]
        var next = 0
        var found: [ScreenElement] = []
        while next < queue.count, found.count < maxElements, Date() < deadline {
            var (element, area) = queue[next]
            next += 1
            let node = Node(element)
            if node.role == "AXWindow", let focused, !CFEqual(element, focused) { continue }
            // These float over whatever they belong to.
            if ["AXMenu", "AXSheet", "AXPopover"].contains(node.role) { area = bounds }
            // Web pages have empty boxes whose contents lie outside them, so those prove nothing.
            if let frame = node.frame, frame.width > 2, frame.height > 2 {
                let visible = frame.intersection(area)
                guard visible.width > 2, visible.height > 2 else { continue }
                if interesting.contains(node.role), let label = node.label {
                    let center = Screen.toNormalized(CGPoint(x: visible.midX, y: visible.midY), in: bounds)
                    // A button's own caption is usually listed again as text inside it.
                    if !found.contains(where: { $0.label == label && abs($0.x - center.x) < 12 && abs($0.y - center.y) < 12 }) {
                        found.append(ScreenElement(role: String(node.role.dropFirst(2)), label: label, x: center.x, y: center.y))
                    }
                }
                if node.role == "AXScrollArea" { area = visible }
            }
            // A closed menu still lists its items; only open ones are on screen.
            if node.role == "AXMenuBarItem", !node.selected { continue }
            queue += visibleChildren(of: element, node).map { ($0, area) }
        }
        return found
    }

    /// Asking a list of thousands for every row would use up all the time before the first one on
    /// screen. Short ones aren't worth the extra question.
    private static func visibleChildren(of element: AXUIElement, _ node: Node) -> [AXUIElement] {
        guard node.children.count > 50 else { return node.children }
        let name = ["AXTable", "AXOutline"].contains(node.role) ? kAXVisibleRowsAttribute : kAXVisibleChildrenAttribute
        guard let visible: [AXUIElement] = attribute(name, of: element), !visible.isEmpty else { return node.children }
        let header: AXUIElement? = attribute(kAXHeaderAttribute, of: element)
        return [header].compactMap { $0 } + visible
    }

    private static func attribute<T>(_ name: String, of element: AXUIElement) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? T
    }

    /// What is in front and where the keyboard goes: facts the model can check itself against.
    struct Focus: @unchecked Sendable {
        var window: String?
        var field: String?
        /// Whether the focused field contains the given text; nil when it can't be read.
        var containsText: Bool?
        /// The focused field itself.
        fileprivate(set) var element: AXUIElement?
    }

    /// Blocking; call off the main thread.
    static func focus(pid: pid_t, lookingFor text: String? = nil) -> Focus {
        let app = application(pid)
        var focus = Focus()
        if let window: AXUIElement = attribute(kAXFocusedWindowAttribute, of: app) { focus.window = Node(window).label }
        if let element: AXUIElement = attribute(kAXFocusedUIElementAttribute, of: app) {
            let node = Node(element)
            focus.element = element
            focus.field = [String(node.role.dropFirst(2)), node.label].compactMap { $0 }.joined(separator: ": ")
            if let text { focus.containsText = node.contains(text) }
        }
        return focus
    }

    /// The address of the page the keyboard goes to, from the web area around the focused field.
    /// Needs no Automation permission. Blocking; call off the main thread.
    static func focusedPage(pid: pid_t) -> URL? {
        var element: AXUIElement? = attribute(kAXFocusedUIElementAttribute, of: application(pid))
        // Chat boxes sit deep in a page, and an embedded frame can have an address of its own: the outermost one counts.
        var page: URL?
        for _ in 0..<80 {
            guard let current = element else { break }
            if let url: URL = attribute("AXURL", of: current), ["http", "https"].contains(url.scheme ?? "") { page = url }
            element = attribute(kAXParentAttribute, of: current)
        }
        return page
    }

    /// The name of the button at a point, also when the point is on its icon or text. Blocking.
    static func button(at point: CGPoint) -> String? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.5)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success else { return nil }
        for _ in 0..<6 {
            guard let current = hit else { return nil }
            if let role: String = attribute(kAXRoleAttribute, of: current), role == kAXButtonRole {
                return [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute].lazy.compactMap { attribute($0, of: current) as String? }.first { !$0.isEmpty }
            }
            hit = attribute(kAXParentAttribute, of: current)
        }
        return nil
    }

    /// Whether a field still contains the given text; nil when it is gone or can't be read. Blocking.
    static func field(_ element: AXUIElement, contains text: String) -> Bool? { Node(element).contains(text) }

    static func minimizeWindows(pid: pid_t) {
        for window: AXUIElement in attribute(kAXWindowsAttribute, of: application(pid)) ?? [] {
            AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
        }
    }

    private struct Node {
        var role = ""
        var label: String?
        var frame: CGRect?
        var children: [AXUIElement] = []
        var selected = false
        var isSecure = false
        var value: String?

        func contains(_ text: String) -> Bool? {
            guard !isSecure, let value else { return nil }
            func plain(_ s: String) -> String { s.components(separatedBy: .whitespacesAndNewlines).joined().lowercased() }
            return plain(value).contains(plain(text))
        }

        init(_ element: AXUIElement) {
            var raw: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, attributes as CFArray, AXCopyMultipleAttributeOptions(), &raw) == .success,
                  let values = raw as? [AnyObject], values.count == attributes.count else { return }
            role = values[0] as? String ?? ""
            selected = values[9] as? Bool ?? false
            isSecure = (values[1] as? String) == "AXSecureTextField"
            value = values[5] as? String
            children = (values[8] as? [AnyObject] ?? []).filter { CFGetTypeID($0) == AXUIElementGetTypeID() }.map { $0 as! AXUIElement }

            var texts = [values[2], values[3], values[4]].compactMap { $0 as? String }
            // Field contents can be private; only plain on-screen text is read back.
            if role == "AXStaticText", let text = value { texts.insert(text, at: 0) }
            if let text = texts.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }).first(where: { !$0.isEmpty }) {
                label = String(text.prefix(60))
            } else if role.hasPrefix("AXText") || role == "AXComboBox" {
                label = isSecure ? "password field" : "unlabeled field"
            }

            var origin = CGPoint.zero, size = CGSize.zero
            if CFGetTypeID(values[6]) == AXValueGetTypeID(), CFGetTypeID(values[7]) == AXValueGetTypeID(),
               AXValueGetValue(values[6] as! AXValue, .cgPoint, &origin), AXValueGetValue(values[7] as! AXValue, .cgSize, &size) {
                frame = CGRect(origin: origin, size: size)
            }
        }
    }
}
