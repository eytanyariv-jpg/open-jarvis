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
    @Published private(set) var notes: [Note] = []
    private let file: URL?
    private let key: SymmetricKey?

    init(file: URL? = Vault.folder?.appendingPathComponent("notes.sealed"), key: SymmetricKey? = ActivityMemory.key()) {
        self.file = file
        self.key = key
        notes = Vault.load([Note].self, from: file, key: key) ?? []
        // Notes from the first build were plain JSON.
        if let old = Vault.folder?.appendingPathComponent("notes.json"), file == Vault.folder?.appendingPathComponent("notes.sealed"),
           let data = try? Data(contentsOf: old), let saved = try? JSONDecoder().decode([Note].self, from: data) {
            notes = saved + notes
            save()
            try? FileManager.default.removeItem(at: old)
        }
    }

    /// Adds a note, or adds to the one with the same title.
    @discardableResult
    func write(title: String, text: String) -> Note {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let index = notes.firstIndex(where: { $0.title.caseInsensitiveCompare(title) == .orderedSame }) {
            notes[index].text += "\n" + text
            notes[index].date = Date()
            let note = notes.remove(at: index)
            notes.insert(note, at: 0)
        } else {
            notes.insert(Note(title: title, text: text), at: 0)
            if notes.count > 500 { notes.removeLast() }
        }
        save()
        return notes[0]
    }

    func remove(_ id: UUID) { notes.removeAll { $0.id == id }; save() }

    /// "Forget that": drops the last line written to the newest note, or the note if that was all
    /// of it. What was forgotten, or nil when there are no notes.
    @discardableResult
    func forgetLast() -> String? {
        guard !notes.isEmpty else { return nil }
        var lines = notes[0].text.components(separatedBy: "\n")
        let gone = lines.removeLast()
        if lines.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            notes.removeFirst()
        } else {
            notes[0].text = lines.joined(separator: "\n")
        }
        save()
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

    private func save() { Vault.save(notes, to: file, key: key) }
}

struct NotesView: View {
    @ObservedObject var notes: JarvisNotes

    var body: some View {
        if notes.notes.isEmpty {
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
