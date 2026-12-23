import AppKit
import SwiftUI

// MARK: - Model

/// What Jarvis puts on the board: cards with facts, live diagrams, and flashcards to study.
struct BoardItem: Identifiable, Equatable {
    struct Node: Equatable { let id: String; let label: String; var detail: String?; var icon: String? }
    struct Edge: Equatable { let from: String; let to: String; var label: String? }
    struct Flashcard: Equatable { let front: String; let back: String; var deck: String? = nil }
    struct Step: Equatable { let math: String; var note: String? }

    enum Content: Equatable {
        case card(kind: String, body: String?, bullets: [String], stat: String?)
        case diagram(kind: DiagramLayout.Kind, nodes: [Node], edges: [Edge])
        case flashcards([Flashcard])
        /// A worked solution, revealed one step at a time.
        case steps([Step])
    }

    let id = UUID()
    let title: String
    var content: Content
    /// The node Jarvis is walking him through right now; the rest dims.
    var focus: String?
}

@MainActor
final class Board: ObservableObject {
    static let shared = Board()
    @Published private(set) var items: [BoardItem] = []
    /// Asks the app to show the board window.
    var onShow: (() -> Void)?
    /// Resizes (factor) and/or parks (side) the board window.
    var onResize: ((CGFloat?, String?) -> Void)?

    init() {}

    /// Earlier boards, newest last, for "undo that".
    private var history: [[BoardItem]] = []

    private func snapshot() {
        history.append(items)
        if history.count > 20 { history.removeFirst() }
    }

    /// Puts the board back the way it was before the last change. False when there's nothing to undo.
    @discardableResult
    func undo() -> Bool {
        guard let last = history.popLast() else { return false }
        withAnimation(.timingCurve(0.2, 0, 0, 1, duration: 0.32)) { items = last }
        onShow?()
        return true
    }

    /// Named layouts he saved this session ("save the board as pricing session").
    private(set) var saved: [String: [BoardItem]] = [:]

    func save(as name: String) throws -> String {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { throw ActionError("Missing name") }
        guard !items.isEmpty else { throw ActionError("The board is empty, nothing to save.") }
        saved[key] = items
        return "Saved the board as \(key) (\(items.count) cards)."
    }

    func restore(_ name: String) throws -> String {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty, let layout = saved[key] ?? saved.first(where: { $0.key.contains(key) || key.contains($0.key) })?.value else {
            throw ActionError(saved.isEmpty ? "No saved boards yet." : "No saved board by that name. Saved: \(saved.keys.sorted().joined(separator: ", ")).")
        }
        snapshot()
        withAnimation(.timingCurve(0.2, 0, 0, 1, duration: 0.32)) { items = layout }
        BoardTabs.shared.tab = .board
        onShow?()
        return "Board restored (\(layout.count) cards)."
    }

    func add(_ item: BoardItem) {
        snapshot()
        withAnimation(.timingCurve(0.2, 0, 0, 1, duration: 0.32)) {
            items.insert(item, at: 0)
            if items.count > 30 { items.removeLast() }
        }
        BoardTabs.shared.tab = .board
        onShow?()
    }

    /// Highlights one node of the newest diagram that has it. Throws a message for the model.
    func focus(_ node: String?) throws -> String {
        guard let index = items.firstIndex(where: {
            if case let .diagram(_, nodes, _) = $0.content { return node == nil || nodes.contains { $0.id == node || $0.label.caseInsensitiveCompare(node ?? "") == .orderedSame } }
            return false
        }), case let .diagram(_, nodes, _) = items[index].content else { throw ActionError("No diagram on the board has that node. Draw one first.") }
        let id = nodes.first { $0.id == node || $0.label.caseInsensitiveCompare(node ?? "") == .orderedSame }?.id
        withAnimation(.timingCurve(0.2, 0, 0, 1, duration: 0.32)) {
            items[index].focus = id
            if index != 0 { items.insert(items.remove(at: index), at: 0) }
        }
        BoardTabs.shared.tab = .board
        onShow?()
        guard let id, let step = nodes.firstIndex(where: { $0.id == id }) else { return "Whole diagram showing again." }
        return "Highlighted step \(step + 1) of \(nodes.count): \(nodes[step].label). Explain just this part, then wait for them."
    }

    /// Reveals a worked solution up to step n (1-based); 0 shows every step.
    func focusStep(_ n: Int) throws -> String {
        guard let index = items.firstIndex(where: { if case .steps = $0.content { return true }; return false }),
              case let .steps(steps) = items[index].content else { throw ActionError("No worked solution on the board. Use show_steps first.") }
        guard n >= 0, n <= steps.count else { throw ActionError("Step must be 0 to \(steps.count).") }
        withAnimation(.timingCurve(0.2, 0, 0, 1, duration: 0.32)) {
            items[index].focus = n == 0 ? nil : String(n)
            if index != 0 { items.insert(items.remove(at: index), at: 0) }
        }
        BoardTabs.shared.tab = .board
        onShow?()
        return n == 0 ? "All steps showing." : "Showing step \(n) of \(steps.count): \(steps[n - 1].math). Explain only this step, then let them try the next one."
    }

    /// Changes a diagram already on the board, the one whose title matches or the newest, in place.
    func updateDiagram(_ args: [String: Any]) throws -> String {
        let wanted = (args["diagram"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        guard let index = items.firstIndex(where: { item in
            guard case .diagram = item.content else { return false }
            return wanted.isEmpty || item.title.localizedCaseInsensitiveContains(wanted)
        }), case let .diagram(kind, nodes, edges) = items[index].content else {
            throw ActionError("No diagram on the board\(wanted.isEmpty ? "" : " called \(wanted)"). Draw one with show_diagram first.")
        }
        let (newNodes, newEdges, summary) = try Self.edit(nodes: nodes, edges: edges, args)
        snapshot()
        withAnimation(.timingCurve(0.2, 0, 0, 1, duration: 0.32)) {
            items[index].content = .diagram(kind: kind, nodes: newNodes, edges: newEdges)
            if let focus = items[index].focus, !newNodes.contains(where: { $0.id == focus }) { items[index].focus = nil }
            if index != 0 { items.insert(items.remove(at: index), at: 0) }
        }
        BoardTabs.shared.tab = .board
        onShow?()
        return summary
    }

    /// The nodes and arrows after an edit. Pure, so it can be tested.
    static func edit(nodes: [BoardItem.Node], edges: [BoardItem.Edge], _ args: [String: Any]) throws -> ([BoardItem.Node], [BoardItem.Edge], String) {
        var nodes = nodes, edges = edges, done: [String] = []
        func resolve(_ name: String) -> String? {
            nodes.first { $0.id == name }?.id ?? nodes.first { $0.label.caseInsensitiveCompare(name) == .orderedSame }?.id
        }
        func icon(_ raw: Any?) -> String? {
            (raw as? String).flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil ? nil : $0 }
        }
        for name in (args["remove_nodes"] as? [Any] ?? []).compactMap({ $0 as? String }) {
            guard let id = resolve(name) else { continue }
            // Keep the chain whole: whatever pointed in now points to whatever came after.
            let ins = edges.filter { $0.to == id && $0.from != id }.map(\.from), outs = edges.filter { $0.from == id && $0.to != id }.map(\.to)
            edges.removeAll { $0.from == id || $0.to == id }
            if ins.count == 1, outs.count == 1, ins[0] != outs[0], !edges.contains(where: { $0.from == ins[0] && $0.to == outs[0] }) {
                edges.append(BoardItem.Edge(from: ins[0], to: outs[0]))
            }
            nodes.removeAll { $0.id == id }
            done.append("removed \(name)")
        }
        for raw in args["rename_nodes"] as? [[String: Any]] ?? [] {
            guard let name = raw["id"] as? String, let id = resolve(name), let i = nodes.firstIndex(where: { $0.id == id }) else { continue }
            let old = nodes[i]
            nodes[i] = BoardItem.Node(id: id, label: (raw["label"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? old.label,
                                      detail: raw["detail"] as? String ?? old.detail, icon: icon(raw["icon"]) ?? old.icon)
            done.append("changed \(nodes[i].label)")
        }
        for raw in args["add_nodes"] as? [[String: Any]] ?? [] {
            guard let label = raw["label"] as? String, !label.isEmpty else { continue }
            var id = raw["id"] as? String ?? label
            while nodes.contains(where: { $0.id == id }) { id += "'" }
            let node = BoardItem.Node(id: id, label: label, detail: raw["detail"] as? String, icon: icon(raw["icon"]))
            if let after = (raw["after"] as? String).flatMap(resolve), let i = nodes.firstIndex(where: { $0.id == after }) {
                nodes.insert(node, at: i + 1)
                // Slots in between: after → new → whatever after pointed to, unless told otherwise.
                if raw["between"] as? Bool != false, let next = edges.firstIndex(where: { $0.from == after }), edges.filter({ $0.from == after }).count == 1 {
                    let to = edges[next].to
                    edges[next] = BoardItem.Edge(from: after, to: id)
                    edges.append(BoardItem.Edge(from: id, to: to))
                } else {
                    edges.append(BoardItem.Edge(from: after, to: id))
                }
            } else {
                nodes.append(node)
            }
            done.append("added \(label)")
        }
        for raw in args["remove_edges"] as? [[String: Any]] ?? [] {
            guard let from = (raw["from"] as? String).flatMap(resolve), let to = (raw["to"] as? String).flatMap(resolve) else { continue }
            edges.removeAll { $0.from == from && $0.to == to }
            done.append("unlinked")
        }
        for raw in args["add_edges"] as? [[String: Any]] ?? [] {
            guard let from = (raw["from"] as? String).flatMap(resolve), let to = (raw["to"] as? String).flatMap(resolve), from != to,
                  !edges.contains(where: { $0.from == from && $0.to == to }) else { continue }
            edges.append(BoardItem.Edge(from: from, to: to, label: raw["label"] as? String))
            done.append("linked")
        }
        guard !done.isEmpty else { throw ActionError("Nothing matched. Use node ids or labels that are on the diagram.") }
        guard nodes.count >= 2, nodes.count <= 40 else { throw ActionError("A diagram needs 2 to 40 nodes.") }
        return (nodes, edges, "Diagram updated: \(done.joined(separator: ", ")). Mention it in a few words at most.")
    }

    func remove(_ id: UUID) { snapshot(); withAnimation(.easeOut(duration: 0.2)) { items.removeAll { $0.id == id } } }
    func clear() { snapshot(); withAnimation(.easeOut(duration: 0.2)) { items.removeAll() } }

    // MARK: From tool calls

    /// Builds an item from a tool's arguments. Throws a message for the model when they don't fit.
    static func item(tool: String, args: [String: Any]) throws -> BoardItem {
        let title = (args["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !title.isEmpty else { throw ActionError("Give it a short title.") }
        switch tool {
        case "show_card":
            let bullets = (args["bullets"] as? [Any] ?? []).compactMap { $0 as? String }.prefix(8)
            let body = args["body"] as? String
            let stat = args["stat"] as? String
            guard body?.isEmpty == false || !bullets.isEmpty || stat?.isEmpty == false else { throw ActionError("A card needs a body, bullets or a stat.") }
            return BoardItem(title: title, content: .card(kind: (args["kind"] as? String ?? "info").lowercased(), body: body, bullets: Array(bullets), stat: stat))
        case "show_diagram":
            let nodes = (args["nodes"] as? [[String: Any]] ?? []).compactMap { raw -> BoardItem.Node? in
                guard let label = raw["label"] as? String else { return nil }
                return BoardItem.Node(id: raw["id"] as? String ?? label, label: label, detail: raw["detail"] as? String,
                                      icon: (raw["icon"] as? String).flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil ? nil : $0 })
            }
            guard Set(nodes.map(\.id)).count == nodes.count else { throw ActionError("Every node needs its own id.") }
            guard nodes.count >= 2, nodes.count <= 40 else { throw ActionError("A diagram needs 2 to 40 nodes.") }
            let ids = Set(nodes.map(\.id))
            var edges = (args["edges"] as? [[String: Any]] ?? []).compactMap { raw -> BoardItem.Edge? in
                guard let from = raw["from"] as? String, let to = raw["to"] as? String, ids.contains(from), ids.contains(to) else { return nil }
                return BoardItem.Edge(from: from, to: to, label: raw["label"] as? String)
            }
            let kind = DiagramLayout.Kind(rawValue: (args["kind"] as? String ?? "flow").lowercased()) ?? .flow
            if edges.isEmpty, kind == .flow { edges = zip(nodes, nodes.dropFirst()).map { BoardItem.Edge(from: $0.id, to: $1.id) } }
            if edges.isEmpty, kind == .mindmap { edges = nodes.dropFirst().map { BoardItem.Edge(from: nodes[0].id, to: $0.id) } }
            return BoardItem(title: title, content: .diagram(kind: kind, nodes: nodes, edges: edges))
        case "show_flashcards":
            let cards = (args["cards"] as? [[String: Any]] ?? []).compactMap { raw -> BoardItem.Flashcard? in
                guard let front = raw["front"] as? String, let back = raw["back"] as? String else { return nil }
                return BoardItem.Flashcard(front: front, back: back)
            }
            guard !cards.isEmpty else { throw ActionError("Flashcards need at least one card with front and back.") }
            return BoardItem(title: title, content: .flashcards(Array(cards.prefix(40))))
        case "show_steps":
            let steps = (args["steps"] as? [[String: Any]] ?? []).compactMap { raw -> BoardItem.Step? in
                guard let math = raw["math"] as? String, !math.isEmpty else { return nil }
                return BoardItem.Step(math: math, note: raw["note"] as? String)
            }
            guard !steps.isEmpty else { throw ActionError("A worked solution needs at least one step with math.") }
            var item = BoardItem(title: title, content: .steps(Array(steps.prefix(30))))
            // Starts on step one, the rest hidden, so he can try each step first.
            item.focus = "1"
            return item
        default:
            throw ActionError("Unknown board tool \(tool)")
        }
    }
}

// MARK: - Layout

/// Where each node of a diagram goes. Pure, so it can be tested.
enum DiagramLayout {
    enum Kind: String { case flow, mindmap, timeline }
    /// Three boxes with their gaps are exactly as wide as the board, so nothing has to shrink.
    static let node = CGSize(width: 144, height: 52)
    static let gap = CGSize(width: 44, height: 12)
    static let margin: CGFloat = 4

    static func layout(_ kind: Kind, nodes: [BoardItem.Node], edges: [BoardItem.Edge]) -> (positions: [String: CGPoint], size: CGSize) {
        switch kind {
        case .flow: return flow(nodes, edges)
        case .mindmap: return mindmap(nodes, edges)
        case .timeline: return timeline(nodes)
        }
    }

    /// Which color family each node gets: the branch of a mind map, the column of a flow,
    /// the position on a timeline.
    static func groups(_ kind: Kind, nodes: [BoardItem.Node], edges: [BoardItem.Edge]) -> [String: Int] {
        switch kind {
        case .timeline, .flow where edges.isEmpty:
            return Dictionary(uniqueKeysWithValues: nodes.enumerated().map { ($1.id, $0) })
        case .flow:
            return levels(nodes, edges)
        case .mindmap:
            let root = root(nodes, edges), neighbors = neighbors(edges)
            var group = [root: -1]
            for (i, id) in neighbors[root, default: []].filter({ $0 != root }).enumerated() where group[id] == nil {
                group[id] = i
                for kid in neighbors[id] ?? [] where group[kid] == nil { group[kid] = i }
            }
            for (i, node) in nodes.enumerated() where group[node.id] == nil { group[node.id] = i }
            return group
        }
    }

    // MARK: Flow

    enum FlowShape { case row, snake, column }

    /// Edges that close a loop ("later, try again"). They don't count when placing the steps.
    static func backEdges(_ nodes: [BoardItem.Node], _ edges: [BoardItem.Edge]) -> Set<Int> {
        var back = Set<Int>(), done = Set<String>(), open = Set<String>()
        func visit(_ id: String) {
            open.insert(id)
            for (i, edge) in edges.enumerated() where edge.from == id {
                if open.contains(edge.to) { back.insert(i) } else if !done.contains(edge.to) { visit(edge.to) }
            }
            open.remove(id)
            done.insert(id)
        }
        for node in nodes where !done.contains(node.id) { visit(node.id) }
        return back
    }

    /// Each node one level after the furthest node pointing to it.
    private static func levels(_ nodes: [BoardItem.Node], _ edges: [BoardItem.Edge]) -> [String: Int] {
        let back = backEdges(nodes, edges)
        var level = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, 0) })
        for _ in nodes {
            for (i, edge) in edges.enumerated() where !back.contains(i) {
                level[edge.to] = max(level[edge.to] ?? 0, (level[edge.from] ?? 0) + 1)
            }
        }
        return level
    }

    /// Three steps run left to right, all the board has room for. A longer plain chain folds into
    /// rows, and a longer branching one runs top to bottom.
    static func flowShape(_ nodes: [BoardItem.Node], _ edges: [BoardItem.Edge]) -> FlowShape {
        let level = levels(nodes, edges)
        let sizes = Dictionary(grouping: level.values, by: { $0 }).mapValues(\.count)
        guard sizes.count > 3 else { return .row }
        let chain = sizes.values.max() == 1 && backEdges(nodes, edges).isEmpty && edges.allSatisfy { (level[$0.to] ?? 0) - (level[$0.from] ?? 0) == 1 }
        return chain ? .snake : .column
    }

    private static func flow(_ nodes: [BoardItem.Node], _ edges: [BoardItem.Edge]) -> ([String: CGPoint], CGSize) {
        let level = levels(nodes, edges), shape = flowShape(nodes, edges)
        let loopRoom: CGFloat = backEdges(nodes, edges).isEmpty ? 0 : 48
        var ranks: [[String]] = Array(repeating: [], count: (level.values.max() ?? 0) + 1)
        for node in nodes { ranks[level[node.id] ?? 0].append(node.id) }
        var positions: [String: CGPoint] = [:]
        switch shape {
        case .snake:
            let perRow = 3
            let step = CGSize(width: node.width + gap.width, height: node.height + 36)
            for (i, ids) in ranks.enumerated() {
                let row = i / perRow, place = i % perRow
                let column = row % 2 == 0 ? place : perRow - 1 - place
                positions[ids[0]] = CGPoint(x: margin + node.width / 2 + CGFloat(column) * step.width, y: margin + node.height / 2 + CGFloat(row) * step.height)
            }
            let rows = CGFloat((ranks.count + perRow - 1) / perRow)
            return (positions, CGSize(width: 2 * margin + CGFloat(perRow) * step.width - gap.width, height: 2 * margin + rows * step.height - 36))
        case .row:
            let step = CGSize(width: node.width + gap.width, height: node.height + gap.height)
            let tallest = CGFloat(ranks.map(\.count).max() ?? 1)
            let size = CGSize(width: 2 * margin + CGFloat(ranks.count) * step.width - gap.width, height: 2 * margin + tallest * step.height - gap.height + loopRoom)
            for (rank, ids) in ranks.enumerated() {
                for (i, id) in ids.enumerated() {
                    positions[id] = CGPoint(x: margin + node.width / 2 + CGFloat(rank) * step.width,
                                            y: (size.height - loopRoom) / 2 + (CGFloat(i) - CGFloat(ids.count - 1) / 2) * step.height)
                }
            }
            return (positions, size)
        case .column:
            // More than three side by side wrap onto another line.
            let perRow = 3, across = node.width + 16
            let widest = CGFloat(min(perRow, ranks.map(\.count).max() ?? 1))
            let size = CGSize(width: 2 * margin + widest * across - 16 + loopRoom, height: 0)
            var y = margin + node.height / 2
            for ids in ranks {
                for start in stride(from: 0, to: ids.count, by: perRow) {
                    if start > 0 { y += node.height + gap.height }
                    let line = ids[start..<min(start + perRow, ids.count)]
                    for (i, id) in line.enumerated() {
                        positions[id] = CGPoint(x: (size.width - loopRoom) / 2 + (CGFloat(i) - CGFloat(line.count - 1) / 2) * across, y: y)
                    }
                }
                y += node.height + 36
            }
            return (positions, CGSize(width: size.width, height: y - 36 - node.height / 2 + margin))
        }
    }

    // MARK: Map

    private static func root(_ nodes: [BoardItem.Node], _ edges: [BoardItem.Edge]) -> String {
        let degree = Dictionary(grouping: edges.flatMap { [$0.from, $0.to] }, by: { $0 }).mapValues(\.count)
        let most = degree.values.max() ?? 0
        return nodes.first { degree[$0.id] ?? 0 == most }?.id ?? nodes[0].id
    }

    private static func neighbors(_ edges: [BoardItem.Edge]) -> [String: [String]] {
        var neighbors: [String: [String]] = [:]
        for edge in edges { neighbors[edge.from, default: []].append(edge.to); neighbors[edge.to, default: []].append(edge.from) }
        return neighbors
    }

    /// A mind map's center, each node's children, and how far out each node is. A node that
    /// nothing connects to hangs off the center.
    static func tree(_ nodes: [BoardItem.Node], _ edges: [BoardItem.Edge]) -> (root: String, kids: [String: [String]], depth: [String: Int]) {
        let root = root(nodes, edges), neighbors = neighbors(edges)
        var kids: [String: [String]] = [:], depth = [root: 0], queue = [root]
        while !queue.isEmpty {
            let id = queue.removeFirst()
            for kid in neighbors[id] ?? [] where depth[kid] == nil {
                depth[kid] = (depth[id] ?? 0) + 1
                kids[id, default: []].append(kid)
                queue.append(kid)
            }
        }
        for node in nodes where depth[node.id] == nil { depth[node.id] = 1; kids[root, default: []].append(node.id) }
        return (root, kids, depth)
    }

    /// A tree: the most connected node, its branches, then their children, each in its own
    /// column so nothing can overlap. A root with only plain branches gets them on both sides, and
    /// a map too deep for three columns becomes an outline with a row for every node.
    private static func mindmap(_ nodes: [BoardItem.Node], _ edges: [BoardItem.Edge]) -> ([String: CGPoint], CGSize) {
        let (root, kids, depth) = tree(nodes, edges)
        let step = CGSize(width: node.width + gap.width, height: node.height + gap.height)
        let branches = kids[root] ?? [], deepest = depth.values.max() ?? 0
        var positions: [String: CGPoint] = [:]
        if deepest == 1, branches.count > 3 {
            let right = Array(branches.prefix((branches.count + 1) / 2)), left = Array(branches.dropFirst(right.count))
            let height = 2 * margin + CGFloat(right.count) * step.height - gap.height
            positions[root] = CGPoint(x: margin + node.width / 2 + step.width, y: height / 2)
            for (column, ids) in [(0, left), (2, right)] {
                for (i, id) in ids.enumerated() {
                    positions[id] = CGPoint(x: margin + node.width / 2 + CGFloat(column) * step.width,
                                            y: height / 2 + (CGFloat(i) - CGFloat(ids.count - 1) / 2) * step.height)
                }
            }
            return (positions, CGSize(width: 2 * margin + 3 * step.width - gap.width, height: height))
        }
        var rows: CGFloat = 0
        if deepest > 2 {
            let indent = min(125, 376 / CGFloat(deepest))
            func list(_ id: String) {
                positions[id] = CGPoint(x: margin + node.width / 2 + CGFloat(depth[id] ?? 0) * indent, y: margin + node.height / 2 + rows * step.height)
                rows += 1
                (kids[id] ?? []).forEach(list)
            }
            list(root)
            return (positions, CGSize(width: 2 * margin + node.width + CGFloat(deepest) * indent, height: 2 * margin + rows * step.height - gap.height))
        }
        func place(_ id: String) -> CGFloat {
            let below = (kids[id] ?? []).map(place)
            let y: CGFloat
            if let first = below.first, let last = below.last { y = (first + last) / 2 } else { y = margin + node.height / 2 + rows * step.height; rows += 1 }
            positions[id] = CGPoint(x: margin + node.width / 2 + CGFloat(depth[id] ?? 0) * step.width, y: y)
            return y
        }
        _ = place(root)
        return (positions, CGSize(width: 2 * margin + CGFloat(deepest + 1) * step.width - gap.width, height: 2 * margin + rows * step.height - gap.height))
    }

    // MARK: Timeline

    /// Up to seven events run along a line; more run down one, where they stay readable.
    static func timelineRunsDown(_ count: Int) -> Bool { count > 7 }
    static let stem: CGFloat = 20
    /// Where the line is: its y when it runs across, its x when it runs down.
    static func timelineAxis(_ count: Int) -> CGFloat { margin + stem + (timelineRunsDown(count) ? node.width : node.height) }

    /// In the order given, on either side of the line in turn.
    private static func timeline(_ nodes: [BoardItem.Node]) -> ([String: CGPoint], CGSize) {
        var positions: [String: CGPoint] = [:]
        let down = timelineRunsDown(nodes.count), axis = timelineAxis(nodes.count)
        let step: CGFloat = down ? 32 : 78
        for (i, node) in nodes.enumerated() {
            let along = margin + (down ? self.node.height : self.node.width) / 2 + CGFloat(i) * step
            let off = (stem + (down ? self.node.width : self.node.height) / 2) * (i % 2 == 0 ? -1 : 1)
            positions[node.id] = down ? CGPoint(x: axis + off, y: along) : CGPoint(x: along, y: axis + off)
        }
        let length = 2 * margin + (down ? node.height : node.width) + CGFloat(nodes.count - 1) * step
        return (positions, down ? CGSize(width: 2 * axis, height: length) : CGSize(width: length, height: 2 * axis))
    }

    // MARK: Lines

    struct Route: Equatable { var start, control1, control2, end: CGPoint
        var middle: CGPoint {
            CGPoint(x: (start.x + 3 * control1.x + 3 * control2.x + end.x) / 8, y: (start.y + 3 * control1.y + 3 * control2.y + end.y) / 8)
        }
    }

    /// From the side of one box to the facing side of the other. Loops go around the outside.
    static func route(from a: CGPoint, to b: CGPoint, down: Bool, back: Bool) -> Route {
        let w = node.width / 2, h = node.height / 2
        if back {
            if down {
                let x = max(a.x, b.x) + w + 60
                return Route(start: CGPoint(x: a.x + w, y: a.y), control1: CGPoint(x: x, y: a.y), control2: CGPoint(x: x, y: b.y), end: CGPoint(x: b.x + w, y: b.y))
            }
            let y = max(a.y, b.y) + h + 60
            return Route(start: CGPoint(x: a.x, y: a.y + h), control1: CGPoint(x: a.x, y: y), control2: CGPoint(x: b.x, y: y), end: CGPoint(x: b.x, y: b.y + h))
        }
        if !down, abs(b.x - a.x) > node.width {
            let side: CGFloat = b.x > a.x ? 1 : -1
            let start = CGPoint(x: a.x + side * w, y: a.y), end = CGPoint(x: b.x - side * w, y: b.y), mid = (start.x + end.x) / 2
            return Route(start: start, control1: CGPoint(x: mid, y: a.y), control2: CGPoint(x: mid, y: b.y), end: end)
        }
        if !down, b.x > a.x, b.y > a.y {
            // An outline: down from the parent's left edge, then across to the child.
            let x = a.x - w + 12
            return Route(start: CGPoint(x: x, y: a.y + h), control1: CGPoint(x: x, y: b.y), control2: CGPoint(x: x, y: b.y), end: CGPoint(x: b.x - w, y: b.y))
        }
        let side: CGFloat = b.y > a.y ? 1 : -1
        let start = CGPoint(x: a.x, y: a.y + side * h), end = CGPoint(x: b.x, y: b.y - side * h), mid = (start.y + end.y) / 2
        return Route(start: start, control1: CGPoint(x: a.x, y: mid), control2: CGPoint(x: b.x, y: mid), end: end)
    }
}

// MARK: - Window

/// Which tab the board window shows; Jarvis switches it when it adds something.
@MainActor
final class BoardTabs: ObservableObject {
    enum Tab: Hashable { case board, notes, calculator }
    static let shared = BoardTabs()
    @Published var tab: Tab = .board
}

/// The board floats next to the user's work, like a whiteboard Jarvis draws on.
@MainActor
final class BoardWindow: NSObject, NSWindowDelegate {
    private var window: NSPanel?
    var isOpen: Bool { window?.isVisible == true }

    func toggle() { isOpen ? close() : show() }

    func show() {
        let window = self.window ?? make()
        self.window = window
        guard !window.isVisible else { return }
        // Where he last left it; the first time, a compact side panel next to his work.
        if !window.setFrameUsingName(Self.frameName) {
            let area = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
            let size = CGSize(width: min(560, area.width * 0.4), height: min(620, area.height - 48))
            window.setFrame(CGRect(x: area.minX + 24, y: area.maxY - size.height - 24, width: size.width, height: size.height), display: false)
        }
        if let area = (window.screen ?? NSScreen.main)?.visibleFrame { window.setFrame(Self.fitted(window.frame, in: area), display: false) }
        window.alphaValue = 0
        window.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.2; window.animator().alphaValue = 1 }
    }

    static let frameName = "JarvisBoard"
    /// Kept here because the window's own `minSize` does not hold once SwiftUI hosts the content.
    nonisolated static let minSize = CGSize(width: 300, height: 240)

    /// A frame that is never too small to use and never off the screen.
    nonisolated static func fitted(_ frame: CGRect, in area: CGRect) -> CGRect {
        let width = min(max(frame.width, minSize.width), area.width)
        let height = min(max(frame.height, minSize.height), area.height)
        return CGRect(x: min(max(frame.minX, area.minX), area.maxX - width),
                      y: min(max(frame.maxY - height, area.minY), area.maxY - height), width: width, height: height)
    }

    /// Grows or shrinks the board around its top-left corner, and can park it on one side.
    func resize(by factor: CGFloat? = nil, side: String? = nil) {
        if window?.isVisible != true { show() }
        guard let window else { return }
        let area = (window.screen ?? NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        var frame = window.frame
        if let factor {
            let width = min(max(frame.width * factor, Self.minSize.width), area.width - 16)
            let height = min(max(frame.height * factor, Self.minSize.height), area.height - 16)
            frame = CGRect(x: frame.minX, y: frame.maxY - height, width: width, height: height)
        }
        switch side {
        case "left": frame.origin = CGPoint(x: area.minX + 16, y: area.maxY - frame.height - 16)
        case "right": frame.origin = CGPoint(x: area.maxX - frame.width - 16, y: area.maxY - frame.height - 16)
        case "bottom left": frame.origin = CGPoint(x: area.minX + 16, y: area.minY + 16)
        case "bottom right": frame.origin = CGPoint(x: area.maxX - frame.width - 16, y: area.minY + 16)
        default: break
        }
        frame = Self.fitted(frame, in: area)
        window.animator().setFrame(frame, display: true)
        window.saveFrame(usingName: Self.frameName)
    }

    func close() { window?.orderOut(nil) }

    /// macOS resizes the board from its edges by itself, so the smallest size has to be held here too.
    func windowWillResize(_ sender: NSWindow, to size: NSSize) -> NSSize {
        NSSize(width: max(size.width, Self.minSize.width), height: max(size.height, Self.minSize.height))
    }

    private func make() -> NSPanel {
        let host = NSHostingView(rootView: BoardView(board: .shared, tabs: .shared, close: { [weak self] in self?.close() },
                                                     resize: { [weak self] factor in self?.resize(by: factor) }))
        host.sizingOptions = []
        let window = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 560, height: 620),
                             styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
        window.contentView = host
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.level = .floating
        window.isMovableByWindowBackground = true
        window.minSize = Self.minSize
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.delegate = self
        window.setFrameAutosaveName(Self.frameName)
        return window
    }
}

// MARK: - Views

/// A dark slate board: graphite surfaces, off-white ink, and the flame color only on the step
/// being explained. Nothing glows.
private enum Slate {
    static let background = Color(red: 0.086, green: 0.086, blue: 0.094)
    static let surface = Color(red: 0.122, green: 0.122, blue: 0.133)
    static let raised = Color(red: 0.153, green: 0.153, blue: 0.165)
    static let hairline = Color.white.opacity(0.08)
    static let ink = Color(red: 0.93, green: 0.93, blue: 0.94)
    static let secondary = Color(red: 0.63, green: 0.63, blue: 0.65)
    static let muted = Color(red: 0.43, green: 0.43, blue: 0.45)
    static let accent = Brand.flame
    static let ease = Animation.timingCurve(0.2, 0, 0, 1, duration: 0.32)
}

private struct BoardView: View {
    @ObservedObject var board: Board
    @ObservedObject var tabs: BoardTabs
    let close: () -> Void
    let resize: (CGFloat) -> Void

    var body: some View {
        VStack(spacing: 0) {
            // Drops the shortcut hint, then tightens up, as the board gets narrower.
            ViewThatFits(in: .horizontal) {
                header(hint: true)
                header(hint: false)
                header(hint: false, compact: true)
            }
            .frame(maxWidth: .infinity).frame(height: 40)
            .background(WindowDragArea())
            Rectangle().fill(Slate.hairline).frame(height: 1)
            Group {
                if tabs.tab == .notes {
                    NotesView(notes: .shared).padding(16)
                } else if tabs.tab == .calculator {
                    CalcView(history: .shared).padding(16)
                } else if board.items.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Nothing on the board yet").font(.system(size: 15, weight: .medium)).foregroundStyle(Slate.ink)
                        Text("Say \"map out the ad funnel\", \"teach me how SAFEs work, step by step\" or \"quiz me on chapter 4\"")
                            .font(.system(size: 13)).foregroundStyle(Slate.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    .padding(24)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(board.items) { item in
                                BoardItemView(item: item, remove: { board.remove(item.id) })
                                    .transition(.opacity.combined(with: .offset(y: 8)))
                                Rectangle().fill(Slate.hairline).frame(height: 1)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .foregroundStyle(Slate.ink)
        .background(Slate.background)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Slate.hairline))
        .overlay(alignment: .bottomTrailing) { ResizeGrip().frame(width: 18, height: 18).padding(4) }
        .environment(\.colorScheme, .dark)
        .frame(minWidth: 300, maxWidth: .infinity, minHeight: 240, maxHeight: .infinity)
    }

    private func header(hint: Bool, compact: Bool = false) -> some View {
        HStack(spacing: compact ? 10 : 14) {
            tab("Board", .board, size: compact ? 12 : 14)
            tab("Notes", .notes, size: compact ? 12 : 14)
            tab("Calculator", .calculator, size: compact ? 12 : 14)
            Spacer(minLength: 0)
            if hint {
                Text("⌥⇧B").font(.system(size: 11, design: .monospaced)).foregroundStyle(Slate.muted)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Slate.hairline))
            }
            if tabs.tab == .board, !board.items.isEmpty {
                Button { board.clear() } label: {
                    if compact { Image(systemName: "trash") } else { Text("Clear") }
                }
                .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Slate.secondary).help("Clear the board")
            }
            HStack(spacing: compact ? 6 : 10) {
                Button { resize(0.85) } label: { Image(systemName: "minus.magnifyingglass") }.help("Smaller")
                Button { resize(1.18) } label: { Image(systemName: "plus.magnifyingglass") }.help("Larger")
            }
            .buttonStyle(.plain).font(.system(size: 12, weight: .medium)).foregroundStyle(Slate.secondary)
            Button(action: close) { Image(systemName: "xmark").font(.system(size: 12, weight: .medium)) }
                .buttonStyle(.plain).foregroundStyle(Slate.secondary).help("Close")
        }
        .lineLimit(1)
        .padding(.horizontal, compact ? 12 : 16)
    }

    private func tab(_ title: String, _ value: BoardTabs.Tab, size: CGFloat) -> some View {
        let on = tabs.tab == value
        return Button { withAnimation(Slate.ease) { tabs.tab = value } } label: {
            Text(title).font(.system(size: size, weight: .medium))
                .foregroundStyle(on ? Slate.ink : Slate.muted)
                .frame(height: 40)
                .overlay(alignment: .bottom) { if on { Rectangle().fill(Slate.ink).frame(height: 2) } }
        }
        .buttonStyle(.plain)
    }
}

private struct BoardItemView: View {
    let item: BoardItem
    let remove: () -> Void
    @State private var hovering = false
    @State private var copied = false

    private var meta: String {
        switch item.content {
        case let .card(kind, _, _, _): return kind == "info" ? "Card" : kind.prefix(1).uppercased() + kind.dropFirst()
        case let .diagram(kind, nodes, _):
            let name = switch kind { case .flow: "Flow"; case .mindmap: "Map"; case .timeline: "Timeline" }
            return "\(name) · \(nodes.count) \(kind == .flow ? "steps" : kind == .timeline ? "events" : "ideas")"
        case let .flashcards(cards): return "Flashcards · \(cards.count)"
        case let .steps(steps): return "Solution · \(steps.count) steps"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(item.title).font(.system(size: 15, weight: .medium))
                Text(meta).font(.system(size: 11, design: .monospaced)).foregroundStyle(Slate.muted)
                Spacer()
                Button { BoardExport.copy(BoardExport.markdown(item)); copied = true } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.plain).foregroundStyle(Slate.muted).opacity(hovering || copied ? 1 : 0).help("Copy as Markdown")
                Button(action: remove) { Image(systemName: "xmark").font(.system(size: 11, weight: .medium)) }
                    .buttonStyle(.plain).foregroundStyle(Slate.muted).opacity(hovering ? 1 : 0).help("Remove")
            }
            switch item.content {
            case let .card(kind, body, bullets, stat): CardBody(kind: kind, text: body, bullets: bullets, stat: stat)
            case let .diagram(kind, nodes, edges): DiagramView(kind: kind, nodes: nodes, edges: edges, focus: item.focus)
            case let .flashcards(cards): FlashcardsView(cards: cards, deck: item.title)
            case let .steps(steps): StepsView(steps: steps, shown: item.focus.flatMap { Int($0) })
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .contentShape(Rectangle())
        .onHover { hovering = $0; if !$0 { copied = false } }
    }
}

private struct CardBody: View {
    let kind: String
    let text: String?
    let bullets: [String]
    let stat: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let stat, !stat.isEmpty {
                Text(stat).font(.system(size: 30, weight: .medium)).monospacedDigit()
                    .foregroundStyle(kind == "warning" || kind == "risk" ? Color.orange : Slate.ink)
            }
            if let text, !text.isEmpty {
                Text(text).font(.system(size: 15)).foregroundStyle(kind == "quote" ? Slate.secondary : Slate.ink)
                    .lineSpacing(3).textSelection(.enabled)
                    .padding(.leading, kind == "quote" ? 16 : 0)
                    .overlay(alignment: .leading) { if kind == "quote" { Rectangle().fill(Slate.muted).frame(width: 2) } }
            }
            if !bullets.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(bullets.indices, id: \.self) { i in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(String(format: "%02d", i + 1)).font(.system(size: 11, design: .monospaced)).foregroundStyle(Slate.muted)
                            Text(bullets[i]).font(.system(size: 14)).textSelection(.enabled)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: 640, alignment: .leading)
    }
}

private struct DiagramView: View {
    let kind: DiagramLayout.Kind
    let nodes: [BoardItem.Node]
    let edges: [BoardItem.Edge]
    var focus: String?
    @State private var drawn = false

    var body: some View {
        let (positions, size) = DiagramLayout.layout(kind, nodes: nodes, edges: edges)
        FitWidth(size: size) {
            GeometryReader { proxy in
                let scale = FitWidth.scale(size, width: proxy.size.width)
                ZStack {
                    DotGrid()
                    drawing(positions, size)
                        .frame(width: size.width, height: size.height)
                        .scaleEffect(scale)
                        .frame(width: size.width * scale, height: size.height * scale)
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
        }
        .onAppear { drawn = true }
    }

    private func drawing(_ positions: [String: CGPoint], _ size: CGSize) -> some View {
        let groups = DiagramLayout.groups(kind, nodes: nodes, edges: edges)
        let near = focus.map { id in Set([id] + edges.filter { $0.from == id || $0.to == id }.flatMap { [$0.from, $0.to] }) }
        let back = kind == .flow ? DiagramLayout.backEdges(nodes, edges) : []
        let down = kind == .flow && DiagramLayout.flowShape(nodes, edges) == .column
        return ZStack(alignment: .topLeading) {
            if kind == .timeline { timeline(positions, size) } else {
                ForEach(edges.indices, id: \.self) { i in
                    let edge = edges[i]
                    if let a = positions[edge.from], let b = positions[edge.to], edge.from != edge.to {
                        let lit = focus != nil && (focus == edge.from || focus == edge.to)
                        let dim = focus != nil && !lit
                        let route = DiagramLayout.route(from: a, to: b, down: down, back: back.contains(i))
                        EdgeShape(route: route, arrow: kind == .flow)
                            .trim(from: 0, to: drawn ? 1 : 0)
                            .stroke(lit ? Slate.accent : Color.white.opacity(dim ? 0.12 : 0.28),
                                    style: StrokeStyle(lineWidth: lit ? 2 : 1.5, lineCap: .round, lineJoin: .round))
                            .animation(.easeOut(duration: 0.5).delay(0.1 + Double(i) * 0.03), value: drawn)
                        if let label = edge.label, !label.isEmpty {
                            Text(label).font(.system(size: 11)).foregroundStyle(Slate.secondary)
                                .lineLimit(1)
                                .padding(.horizontal, 4).padding(.vertical, 2)
                                .background(Slate.background)
                                .position(route.middle)
                                .opacity(drawn ? (dim ? 0.45 : 1) : 0)
                        }
                    }
                }
            }
            ForEach(nodes.indices, id: \.self) { i in
                let node = nodes[i]
                if let point = positions[node.id] {
                    NodeView(node: node, step: kind == .mindmap ? nil : i + 1, isRoot: kind == .mindmap && groups[node.id] == -1,
                             focused: focus == node.id, dimmed: near.map { !$0.contains(node.id) } ?? false)
                        .position(point)
                        .opacity(drawn ? 1 : 0)
                        .offset(y: drawn ? 0 : 6)
                        .animation(.easeOut(duration: 0.3).delay(drawn ? 0 : Double(i) * 0.04), value: drawn)
                        .animation(Slate.ease, value: focus)
                }
            }
        }
    }

    /// The line, and for each event a stem to its box and a dot on the line.
    @ViewBuilder private func timeline(_ positions: [String: CGPoint], _ size: CGSize) -> some View {
        let down = DiagramLayout.timelineRunsDown(nodes.count), axis = DiagramLayout.timelineAxis(nodes.count)
        Path { path in
            path.move(to: down ? CGPoint(x: axis, y: 8) : CGPoint(x: 8, y: axis))
            path.addLine(to: down ? CGPoint(x: axis, y: size.height - 8) : CGPoint(x: size.width - 8, y: axis))
        }
        .trim(from: 0, to: drawn ? 1 : 0)
        .stroke(Color.white.opacity(0.28), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
        .animation(.easeOut(duration: 0.5), value: drawn)
        ForEach(nodes.indices, id: \.self) { i in
            if let point = positions[nodes[i].id] {
                let on = focus == nodes[i].id
                let dot = down ? CGPoint(x: axis, y: point.y) : CGPoint(x: point.x, y: axis)
                Path { path in path.move(to: dot); path.addLine(to: point) }
                    .stroke(on ? Slate.accent : Color.white.opacity(0.16), lineWidth: on ? 2 : 1.5)
                    .opacity(drawn ? 1 : 0)
                Circle().fill(on ? Slate.accent : Slate.secondary).frame(width: 7, height: 7)
                    .background(Circle().fill(Slate.background).frame(width: 15, height: 15))
                    .position(dot)
                    .opacity(drawn ? 1 : 0)
            }
        }
    }
}

/// Takes the full width and the height the diagram needs at that width. Small diagrams grow
/// never past their natural size, so the board stays compact.
private struct FitWidth: Layout {
    let size: CGSize

    static func scale(_ size: CGSize, width: CGFloat) -> CGFloat { min(1, max(width, 1) / size.width) }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? size.width
        return CGSize(width: width, height: size.height * Self.scale(size, width: width))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for view in subviews { view.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size)) }
    }
}

/// Faint dots, like a whiteboard.
private struct DotGrid: View {
    var body: some View {
        Canvas { context, size in
            let spacing: CGFloat = 20
            var y: CGFloat = spacing / 2
            while y < size.height {
                var x: CGFloat = spacing / 2
                while x < size.width {
                    context.fill(Path(ellipseIn: CGRect(x: x - 0.75, y: y - 0.75, width: 1.5, height: 1.5)), with: .color(.white.opacity(0.06)))
                    x += spacing
                }
                y += spacing
            }
        }
        .allowsHitTesting(false)
    }
}

private struct EdgeShape: Shape {
    let route: DiagramLayout.Route
    let arrow: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let end = route.end
        path.move(to: route.start)
        path.addCurve(to: end, control1: route.control1, control2: route.control2)
        guard arrow else { return path }
        // Lines always arrive straight on, so the arrow points along one axis.
        let dx = end.x - route.control2.x, dy = end.y - route.control2.y
        if abs(dx) > abs(dy) {
            let back: CGFloat = dx > 0 ? -7 : 7
            path.move(to: CGPoint(x: end.x + back, y: end.y - 4)); path.addLine(to: end); path.addLine(to: CGPoint(x: end.x + back, y: end.y + 4))
        } else {
            let back: CGFloat = dy > 0 ? -7 : 7
            path.move(to: CGPoint(x: end.x - 4, y: end.y + back)); path.addLine(to: end); path.addLine(to: CGPoint(x: end.x + 4, y: end.y + back))
        }
        return path
    }
}

private struct NodeView: View {
    let node: BoardItem.Node
    let step: Int?
    let isRoot: Bool
    let focused: Bool
    let dimmed: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        HStack(alignment: .center, spacing: 7) {
            if let icon = node.icon {
                Image(systemName: icon).font(.system(size: 14))
                    .foregroundStyle(isRoot ? Slate.background.opacity(0.7) : focused ? Slate.accent : Slate.secondary)
                    .frame(width: 20, height: 20)
            } else if let step {
                Text(String(format: "%02d", step)).font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(focused ? Slate.accent : Slate.muted)
                    .frame(width: 20)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(node.label).font(.system(size: 12.5, weight: .medium)).lineLimit(node.detail?.isEmpty == false ? 1 : 2).minimumScaleFactor(0.8)
                    .foregroundStyle(isRoot ? Slate.background : Slate.ink)
                if let detail = node.detail, !detail.isEmpty {
                    Text(detail).font(.system(size: 11)).foregroundStyle(isRoot ? Slate.background.opacity(0.7) : Slate.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .frame(width: DiagramLayout.node.width, height: DiagramLayout.node.height)
        .background(shape.fill(isRoot ? Slate.ink : focused ? Slate.raised : Slate.surface))
        .overlay(shape.strokeBorder(focused ? Slate.accent : Slate.hairline, lineWidth: focused ? 1.5 : 1))
        .opacity(dimmed ? 0.5 : 1)
        // Solid behind a dimmed box, so lines don't show through it.
        .background(shape.fill(Slate.background))
    }
}

/// A worked solution like a page of working: one line of math per step, the current one
/// marked, the ones ahead hidden until he has tried them.
private struct StepsView: View {
    let steps: [BoardItem.Step]
    /// Steps up to this one show; nil shows them all.
    let shown: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(steps.indices, id: \.self) { i in
                let visible = shown.map { i < $0 } ?? true
                let current = shown == i + 1
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    Text(String(format: "%02d", i + 1)).font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(current ? Slate.accent : Slate.muted).frame(width: 20, alignment: .leading)
                    VStack(alignment: .leading, spacing: 4) {
                        if visible {
                            Text(steps[i].math).font(.system(size: 16, design: .monospaced)).foregroundStyle(Slate.ink).textSelection(.enabled)
                            if let note = steps[i].note, !note.isEmpty {
                                Text(note).font(.system(size: 13)).foregroundStyle(Slate.secondary)
                            }
                        } else {
                            Text("Your turn first").font(.system(size: 13)).foregroundStyle(Slate.muted)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 8).padding(.leading, 12)
                .overlay(alignment: .leading) { Rectangle().fill(current ? Slate.accent : .clear).frame(width: 2) }
                .opacity(visible ? 1 : 0.6)
                .animation(Slate.ease, value: shown)
                if i < steps.count - 1 { Rectangle().fill(Slate.hairline).frame(height: 1).padding(.leading, 48) }
            }
        }
        .frame(maxWidth: 720, alignment: .leading)
    }
}

private struct FlashcardsView: View {
    let cards: [BoardItem.Flashcard]
    let deck: String
    @State private var round: StudyRound
    @State private var flipped = false

    init(cards: [BoardItem.Flashcard], deck: String) {
        self.cards = cards
        self.deck = deck
        _round = State(initialValue: StudyRound(count: cards.count))
    }

    var body: some View {
        if let index = round.current { question(index) } else { finished }
    }

    private var finished: some View {
        HStack(spacing: 8) {
            Text("All \(cards.count) known").font(.system(size: 13, weight: .medium)).foregroundStyle(Slate.ink)
            Spacer()
            Button { round = StudyRound(count: cards.count) } label: { secondary("Start over") }.buttonStyle(.plain)
        }
        .frame(maxWidth: 680)
    }

    private func question(_ index: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ZStack {
                face(cards[index].front, label: "Question").opacity(flipped ? 0 : 1)
                face(cards[index].back, label: "Answer")
                    .rotation3DEffect(.degrees(180), axis: (0, 1, 0)).opacity(flipped ? 1 : 0)
            }
            .rotation3DEffect(.degrees(flipped ? 180 : 0), axis: (0, 1, 0), perspective: 0.4)
            .animation(.timingCurve(0.2, 0, 0, 1, duration: 0.4), value: flipped)
            .onTapGesture { flipped.toggle() }
            HStack(spacing: 8) {
                Text("\(index + 1) of \(cards.count)").font(.system(size: 12, design: .monospaced)).foregroundStyle(Slate.secondary)
                Text("·  \(round.known) known").font(.system(size: 12, design: .monospaced)).foregroundStyle(Slate.muted)
                Spacer()
                if flipped {
                    Button { next(index, knewIt: false) } label: { secondary("Again") }.buttonStyle(.plain)
                    Button { next(index, knewIt: true) } label: { primary("Got it") }.buttonStyle(.plain)
                } else {
                    Button { flipped = true } label: { primary("Show answer") }.buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: 680)
    }

    private func face(_ text: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(label).font(.system(size: 11, design: .monospaced)).foregroundStyle(label == "Answer" ? Slate.accent : Slate.muted)
            Spacer(minLength: 0)
            Text(text).font(.system(size: 17, weight: .medium)).lineSpacing(3).textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 140, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Slate.surface))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Slate.hairline))
    }

    private func primary(_ title: String) -> some View {
        Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(Slate.background)
            .padding(.horizontal, 16).frame(height: 32).background(RoundedRectangle(cornerRadius: 8).fill(Slate.ink))
    }

    private func secondary(_ title: String) -> some View {
        Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(Slate.ink)
            .padding(.horizontal, 16).frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 8).fill(Slate.raised))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Slate.hairline))
    }

    private func next(_ index: Int, knewIt: Bool) {
        guard StudyDecks.shared.record(deck: cards[index].deck ?? deck, front: cards[index].front, knew: knewIt) else {
            Toasts.shared.show(StudyDecks.shared.warning ?? "This card is no longer saved.", icon: "exclamationmark.triangle")
            return
        }
        round.answer(knewIt: knewIt)
        flipped = false
    }
}

// MARK: - Preview

extension BoardWindow {
    /// `Jarvis --board-preview out.png`: renders the board with sample content, to check the look.
    static func renderPreview(to path: String, scene: String = "flow") throws {
        let board = Board()
        for (tool, args) in previewScenes[scene] ?? previewScenes["flow"]! {
            var item = try Board.item(tool: tool, args: args)
            item.focus = args["focus"] as? String
            board.add(item)
        }
        let tabs = BoardTabs()
        if scene == "calculator" {
            tabs.tab = .calculator
            CalcHistory.shared.add("(3.5^2 + 4) / 2", "8.125", byJarvis: true)
            CalcHistory.shared.add("18400 * 12", "220,800", byJarvis: false)
        }
        // ImageRenderer leaves scroll views empty, so draw a real window that is never shown.
        _ = NSApplication.shared
        let size = CGSize(width: 560, height: 620)
        let host = NSHostingView(rootView: BoardView(board: board, tabs: tabs, close: {}, resize: { _ in }))
        host.sizingOptions = []
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(2)) // let the drawing animation finish
        guard let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
                                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { throw ActionError("Could not render") }
        image.size = size
        host.cacheDisplay(in: host.bounds, to: image)
        guard let png = image.representation(using: .png, properties: [:]) else { throw ActionError("Could not render") }
        try png.write(to: URL(fileURLWithPath: path))
    }

    private static let previewScenes: [String: [(String, [String: Any])]] = [
        "flow": [
            ("show_card", ["title": "Bake sale so far", "stat": "$640", "kind": "stat",
                           "body": "Up from $410 last spring. Lemon bars sold out first both days."]),
            ("show_diagram", ["title": "Next bake sale", "kind": "flow", "focus": "bake",
                "nodes": [
                    ["id": "poll", "label": "Ask around", "detail": "Monday", "icon": "list.bullet.rectangle"],
                    ["id": "shop", "label": "Buy ingredients", "icon": "cart"],
                    ["id": "bake", "label": "Bake in two teams", "detail": "Friday night", "icon": "flame"],
                    ["id": "sell", "label": "Sell at the game", "icon": "sportscourt"],
                    ["id": "count", "label": "Count and thank", "icon": "checkmark.seal"],
                ],
                "edges": [["from": "poll", "to": "shop"], ["from": "shop", "to": "bake"], ["from": "bake", "to": "sell"], ["from": "sell", "to": "count"]]]),
        ],
        "map": [
            ("show_diagram", ["title": "Photosynthesis", "kind": "mindmap", "focus": "light",
                "nodes": [
                    ["id": "root", "label": "Photosynthesis", "detail": "Light into sugar", "icon": "leaf"],
                    ["id": "light", "label": "Light reactions", "detail": "In the thylakoid", "icon": "sun.max"],
                    ["id": "calvin", "label": "Calvin cycle", "detail": "In the stroma", "icon": "arrow.triangle.2.circlepath"],
                    ["id": "in", "label": "What goes in", "icon": "arrow.down.circle"],
                    ["id": "out", "label": "What comes out", "icon": "arrow.up.circle"],
                    ["id": "atp", "label": "ATP and NADPH", "icon": "bolt"],
                    ["id": "water", "label": "Water splits", "icon": "drop"],
                    ["id": "co2", "label": "Carbon dioxide", "icon": "cloud"],
                    ["id": "o2", "label": "Oxygen", "icon": "wind"],
                    ["id": "sugar", "label": "Glucose", "icon": "cube"],
                ],
                "edges": [["from": "root", "to": "light"], ["from": "root", "to": "calvin"], ["from": "root", "to": "in"], ["from": "root", "to": "out"],
                          ["from": "light", "to": "atp"], ["from": "light", "to": "water"], ["from": "in", "to": "co2"],
                          ["from": "out", "to": "o2"], ["from": "out", "to": "sugar"]]]),
        ],
        "timeline": [
            ("show_flashcards", ["title": "Quick quiz", "cards": [["front": "What does a SAFE convert into?", "back": "Equity, at the next priced round"], ["front": "b", "back": "c"]]]),
            ("show_diagram", ["title": "Launch plan", "kind": "timeline", "focus": "b",
                "nodes": [
                    ["id": "a", "label": "Script the ads", "detail": "Mon", "icon": "pencil"],
                    ["id": "b", "label": "Film three takes", "detail": "Wed", "icon": "video"],
                    ["id": "c", "label": "Launch in Texas", "detail": "Fri", "icon": "paperplane"],
                    ["id": "d", "label": "Read the numbers", "detail": "Next Tue", "icon": "chart.bar"],
                    ["id": "e", "label": "Scale the winner", "detail": "Next Fri", "icon": "arrow.up.right"],
                ]]),
        ],
        "deep": [
            ("show_diagram", ["title": "Biology", "kind": "mindmap", "focus": "c",
                "nodes": [["id": "a", "label": "Cell"], ["id": "b", "label": "Nucleus"], ["id": "c", "label": "DNA"], ["id": "d", "label": "Genes", "detail": "Instructions"],
                          ["id": "e", "label": "Ribosomes make proteins"], ["id": "f", "label": "Membrane"]],
                "edges": [["from": "a", "to": "b"], ["from": "a", "to": "e"], ["from": "a", "to": "f"], ["from": "b", "to": "c"], ["from": "c", "to": "d"]]]),
        ],
        "long": [
            ("show_diagram", ["title": "Ten events", "kind": "timeline", "focus": "4", "nodes": (1...10).map { ["id": "\($0)", "label": "Event \($0)", "detail": "Day \($0)"] }]),
        ],
        "steps": [
            ("show_steps", ["title": "Solve 2x + 6 = 14", "focus": "2", "steps": [
                ["math": "2x + 6 = 14", "note": "Start with what we know"],
                ["math": "2x = 8", "note": "Subtract 6 from both sides"],
                ["math": "x = 4", "note": "Divide both sides by 2"],
            ]]),
        ],
        "branch": [
            ("show_diagram", ["title": "Lead routing", "kind": "flow",
                "nodes": [
                    ["id": "a", "label": "New lead", "icon": "person"], ["id": "b", "label": "Qualified?", "icon": "questionmark.circle"],
                    ["id": "c", "label": "Book a call", "detail": "Same day", "icon": "phone"], ["id": "d", "label": "Nurture by text", "detail": "Every two weeks", "icon": "message"],
                    ["id": "e", "label": "Closed", "icon": "checkmark.seal"],
                ],
                "edges": [["from": "a", "to": "b"], ["from": "b", "to": "c", "label": "yes"], ["from": "b", "to": "d", "label": "no"], ["from": "c", "to": "e"], ["from": "d", "to": "b", "label": "later"]]]),
        ],
    ]
}


/// Drags the borderless board by its header, the way a title bar would.
private struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
        override func mouseUp(with event: NSEvent) {
            if let window { window.saveFrame(usingName: BoardWindow.frameName) }
        }
    }
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// A corner grip that resizes the board as it is dragged.
struct ResizeGrip: NSViewRepresentable {
    final class GripView: NSView {
        private var start: (mouse: NSPoint, frame: NSRect)?
        // The board moves by its background; this corner must resize instead.
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            start = (NSEvent.mouseLocation, window.frame)
        }
        override func mouseDragged(with event: NSEvent) {
            guard let window, let start else { return }
            let now = NSEvent.mouseLocation
            let width = max(BoardWindow.minSize.width, start.frame.width + now.x - start.mouse.x)
            let height = max(BoardWindow.minSize.height, start.frame.height - (now.y - start.mouse.y))
            window.setFrame(NSRect(x: start.frame.minX, y: start.frame.maxY - height, width: width, height: height), display: true)
        }
        override func mouseUp(with event: NSEvent) {
            start = nil
            window?.saveFrame(usingName: BoardWindow.frameName)
        }
        override func draw(_ dirtyRect: NSRect) {
            NSColor.white.withAlphaComponent(0.25).setStroke()
            for i in 1...3 {
                let inset = CGFloat(i) * 4
                let path = NSBezierPath()
                path.move(to: NSPoint(x: bounds.maxX - inset, y: bounds.minY + 2))
                path.line(to: NSPoint(x: bounds.maxX - 2, y: bounds.minY + inset))
                path.lineWidth = 1
                path.stroke()
            }
        }
    }
    func makeNSView(context: Context) -> NSView { GripView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
