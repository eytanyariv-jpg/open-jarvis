import AppKit
import CryptoKit
import SwiftUI

/// Jarvis's notebook: things it writes down for the user on its own (ideas, decisions,
/// facts from a brainstorm, study notes). Kept on this Mac, shown in the board's Notes tab.
@MainActor
final class JarvisNotes: ObservableObject {
    struct Note: Identifiable, Codable, Equatable {
        var id = UUID()
        var title: String
        var text: String
        var date = Date()
    }

    static let shared = JarvisNotes()
    @Published private var storage: StoredRows<Note>
    var notes: [Note] { storage.values }
    var warning: String? { storage.warning }

    init(file: URL? = Vault.folder?.appendingPathComponent("notes.sealed"), key: SymmetricKey? = ActivityMemory.key()) {
        storage = StoredRows("notes", at: file, key: key)
        guard !storage.needsReload, let file, file.lastPathComponent == "notes.sealed" else { return }
        let legacy = file.deletingLastPathComponent().appendingPathComponent("notes.json")
        guard let info = try? FileManager.default.attributesOfItem(atPath: legacy.path),
              info[.type] as? FileAttributeType == .typeRegular,
              let data = try? Data(contentsOf: legacy),
              let old = try? JSONDecoder().decode([Note].self, from: data), !old.isEmpty else { return }
        // A retry after an interrupted migration must not import the same rows twice.
        var seen = Dictionary(notes.map { ($0.id, $0) }, uniquingKeysWith: { current, _ in current })
        var missing: [Note] = []
        for note in old {
            if let current = seen[note.id] {
                guard current == note else { return } // Keep both files for recovery.
            } else {
                missing.append(note)
                seen[note.id] = note
            }
        }
        guard storage.replace(with: missing + notes),
              (try? Data(contentsOf: legacy)) == data else { return }
        try? FileManager.default.removeItem(at: legacy)
    }

    /// Commit an entire edit at once, including a replacement procedure.
    @discardableResult
    func write(title: String, text: String, replacing: Bool = false) throws -> Note {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !title.isEmpty else { throw ActionError("A note needs a title and text.") }
        var updated = notes
        var note = Note(title: title, text: text)
        if let index = updated.firstIndex(where: { $0.title.caseInsensitiveCompare(title) == .orderedSame }) {
            note = updated.remove(at: index)
            note.text = replacing ? text : note.text + "\n" + text
            note.date = Date()
        }
        updated.insert(note, at: 0)
        guard storage.replace(with: updated) else { throw ActionError(warning ?? "Note was not saved.") }
        return note
    }

    func remove(_ id: UUID) { storage.replace(with: notes.filter { $0.id != id }) }

    @discardableResult
    func forgetLast() throws -> String? {
        guard !notes.isEmpty else {
            if let warning { throw ActionError(warning) }
            return nil
        }
        var updated = notes
        var lines = updated[0].text.components(separatedBy: "\n")
        let gone = lines.removeLast()
        if lines.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            updated.removeFirst()
        } else {
            updated[0].text = lines.joined(separator: "\n")
        }
        guard storage.replace(with: updated) else { throw ActionError(warning ?? "Note was not changed.") }
        return gone
    }

    /// Notes whose title or text has every word of the query; newest first.
    func search(_ query: String, limit: Int = 8) -> [Note] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        return Array(notes.filter { note in
            let hay = (note.title + " " + note.text).lowercased()
            return words.allSatisfy { hay.contains($0) }
        }.prefix(limit))
    }
}

struct NotesView: View {
    @ObservedObject var notes: JarvisNotes

    var body: some View {
        if let warning = notes.warning {
            Label(warning, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
        }
        if notes.notes.isEmpty && notes.warning == nil {
            VStack(alignment: .leading, spacing: 8) {
                Text("No notes yet").font(.system(size: 17, weight: .medium))
                Text("Jarvis writes down ideas, decisions and what you learn here, on its own")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(notes.notes) { note in
                        NoteRow(note: note, remove: { notes.remove(note.id) })
                    }
                }
                .padding(.bottom, 8)
            }
        }
    }
}

private struct NoteRow: View {
    let note: JarvisNotes.Note
    let remove: () -> Void
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(note.title).font(.system(size: 15, weight: .medium))
                Spacer()
                Text(note.date, style: .relative).font(.system(size: 9)).foregroundStyle(.tertiary)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(note.title + "\n" + note.text, forType: .string)
                } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).opacity(hovering ? 1 : 0)
                Button(action: remove) { Image(systemName: "trash") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).opacity(hovering ? 1 : 0)
            }
            Text(note.text).font(.system(size: 13)).foregroundStyle(.secondary).lineSpacing(3).textSelection(.enabled)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.primary.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.08)))
        .onHover { hovering = $0 }
    }
}
