import AppKit
import CryptoKit
import SwiftUI

/// Everything Jarvis is doing or did, and what the user transcribed, for the pop-up task sheet.
@MainActor
final class JarvisTasks: ObservableObject {
    struct Item: Identifiable, Equatable, Codable {
        enum Kind: String, Equatable, Codable { case voice, backOffice, transcript, typed, todo }
        enum State: String, Equatable, Codable { case working, done, failed, waiting }
        var id = UUID()
        var kind: Kind
        var title: String
        var detail: String?
        var state: State
        var date = Date()
        /// When it was checked off, which can be days after it was added.
        var finished: Date?
    }

    static let shared = JarvisTasks(file: Vault.folder?.appendingPathComponent("todos.sealed"))
    @Published private var storage: StoredRows<Item>
    var items: [Item] { storage.values }
    var warning: String? { storage.warning }

    init(file: URL? = nil, key: SymmetricKey? = nil) {
        storage = StoredRows("tasks", at: file, key: file == nil ? nil : key ?? ActivityMemory.key()) { $0.kind == .todo }
    }

    @discardableResult
    func add(_ kind: Item.Kind, _ title: String, state: Item.State = .working, detail: String? = nil) -> UUID? {
        let item = Item(kind: kind, title: title.trimmingCharacters(in: .whitespacesAndNewlines), detail: detail, state: state)
        guard kind != .todo || !item.title.isEmpty else { return nil }
        var changed = [item] + items
        while changed.count > 60, let old = changed.lastIndex(where: { $0.kind != .todo }) { changed.remove(at: old) }
        return storage.replace(with: changed) ? item.id : nil
    }

    func update(_ id: UUID?, title: String? = nil, state: Item.State? = nil, detail: String? = nil) {
        guard let id, let index = items.firstIndex(where: { $0.id == id }) else { return }
        var changed = items
        if let title { changed[index].title = title }
        if let state, state != changed[index].state {
            changed[index].state = state
            changed[index].finished = state == .done ? Date() : nil
        }
        if let detail, !detail.isEmpty { changed[index].detail = detail }
        storage.replace(with: changed)
    }

    /// The newest back-office job still running, for matching its answer.
    var latestBackOffice: UUID? { items.first { $0.kind == .backOffice && $0.state == .working }?.id }

    func clearFinished() { storage.replace(with: items.filter { $0.state != .done && $0.state != .failed }) }
    func remove(_ id: UUID) { storage.replace(with: items.filter { $0.id != id }) }
}

/// A small floating sheet: give Jarvis a task, watch what it is doing, act on transcripts.
/// Option+Shift+T or the panel opens it. It floats over every app and never steals the front.
@MainActor
final class TaskSheet {
    private final class Window: NSPanel {
        override var canBecomeKey: Bool { true }
        override func cancelOperation(_ sender: Any?) { orderOut(nil) }
    }

    private var window: Window?
    var isOpen: Bool { window?.isVisible == true }

    func toggle(agent: Agent, act: @escaping (String) -> Void) {
        if isOpen { return close() }
        let window = self.window ?? make(agent: agent, act: act)
        self.window = window
        let area = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        window.setFrameOrigin(CGPoint(x: area.maxX - window.frame.width - 16, y: area.maxY - window.frame.height - 12))
        window.alphaValue = 0
        window.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { $0.duration = 0.18; window.animator().alphaValue = 1 }
    }

    func show(agent: Agent, act: @escaping (String) -> Void) { if !isOpen { toggle(agent: agent, act: act) } }

    func close() { window?.orderOut(nil) }

    private func make(agent: Agent, act: @escaping (String) -> Void) -> Window {
        let view = TaskSheetView(agent: agent, tasks: .shared, act: act, close: { [weak self] in self?.close() })
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = Window(contentRect: CGRect(x: 0, y: 0, width: 340, height: 440),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.contentView = host
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.level = .floating
        window.isMovableByWindowBackground = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return window
    }
}

private struct TaskSheetView: View {
    @ObservedObject var agent: Agent
    @ObservedObject var tasks: JarvisTasks
    let act: (String) -> Void
    let close: () -> Void
    @State private var draft = ""
    @FocusState private var typing: Bool

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                FlameShape().fill(Brand.gradient).frame(width: 14, height: 18)
                Text("Jarvis").font(.system(size: 14, weight: .semibold))
                Label(agent.mode.title, systemImage: agent.mode.icon)
                    .font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Capsule().fill(.primary.opacity(0.08)))
                Spacer()
                if tasks.items.contains(where: { $0.state == .done || $0.state == .failed }) {
                    Button("Clear") { withAnimation { tasks.clearFinished() } }.buttonStyle(.plain)
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Button(action: close) { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                TextField("Give Jarvis a task…", text: $draft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($typing)
                    .onSubmit(send)
                Button(action: send) {
                    Image(systemName: "arrow.up").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 22, height: 22).background(Circle().fill(draft.isEmpty ? AnyShapeStyle(.gray.opacity(0.4)) : AnyShapeStyle(Brand.gradient)))
                }
                .buttonStyle(.plain).disabled(draft.isEmpty)
            }
            .padding(.horizontal, 11).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.primary.opacity(0.07)))
            if let warning = tasks.warning {
                Label(warning, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
            }
            if tasks.items.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "checklist").font(.system(size: 22)).foregroundStyle(.tertiary)
                    Text("Tasks you give Jarvis show up here.").font(.system(size: 12)).foregroundStyle(.secondary)
                    Text("Option Shift D transcribes anywhere.").font(.system(size: 11)).foregroundStyle(.tertiary)
                }
                .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(tasks.items) { item in
                            TaskRow(item: item, check: { withAnimation(.spring(duration: 0.3)) { tasks.update(item.id, state: item.state == .done ? .waiting : .done) } }, act: { act(item.detail.map { item.title + " (" + $0 + ")" } ?? item.title); tasks.update(item.id, state: .working) }, dismiss: { withAnimation { tasks.remove(item.id) } })
                                .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .opacity))
                        }
                    }
                    .animation(.spring(duration: 0.3), value: tasks.items)
                }
            }
        }
        .padding(14)
        .frame(width: 340, height: 440)
        .background(Glass(cornerRadius: 20))
        .onAppear { typing = true }
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        act(text)
    }
}

private struct TaskRow: View {
    let item: JarvisTasks.Item
    let check: () -> Void
    let act: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            icon.frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(kindLabel).font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                    Text(item.date, style: .time).font(.system(size: 9)).foregroundStyle(.tertiary)
                }
                Text(item.title).font(.system(size: 12, weight: .medium)).lineLimit(3).textSelection(.enabled)
                    .strikethrough(item.kind == .todo && item.state == .done)
                    .foregroundStyle(item.kind == .todo && item.state == .done ? .secondary : .primary)
                if let detail = item.detail {
                    Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled)
                }
                if item.state == .waiting {
                    HStack(spacing: 6) {
                        Button(item.kind == .todo ? "Have Jarvis do it" : "Have Jarvis act on it", action: act)
                            .buttonStyle(.plain).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 9).padding(.vertical, 4).background(Capsule().fill(Brand.gradient))
                        Button("Dismiss", action: dismiss).buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.primary.opacity(item.state == .working ? 0.09 : 0.05)))
    }

    private var kindLabel: String {
        switch item.kind {
        case .voice: return "YOU SAID"
        case .typed: return "YOU TYPED"
        case .backOffice: return "BACK OFFICE"
        case .transcript: return "TRANSCRIPT"
        case .todo: return "TO-DO"
        }
    }

    @ViewBuilder private var icon: some View {
        if item.kind == .todo, item.state != .working {
            Button(action: check) {
                Image(systemName: item.state == .done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15)).foregroundStyle(item.state == .done ? AnyShapeStyle(.green) : AnyShapeStyle(Brand.flame))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain).help(item.state == .done ? "Mark not done" : "Mark done")
        } else {
            stateIcon
        }
    }

    @ViewBuilder private var stateIcon: some View {
        switch item.state {
        case .working: ProgressView().controlSize(.small)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .waiting: Image(systemName: "text.bubble.fill").foregroundStyle(Brand.flame)
        }
    }
}
