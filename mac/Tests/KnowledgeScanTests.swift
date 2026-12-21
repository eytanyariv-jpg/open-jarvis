import Foundation
import Testing
@testable import Jarvis

@Suite struct KnowledgeScanTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    @Test func oneReadPerFileAndNoStaleResults() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let note = root.appendingPathComponent("team.md")
        try "We met Klaus yesterday.".write(to: note, atomically: true, encoding: .utf8)
        var reads = 0
        let request = try Knowledge.readDocuments(in: [("team", root), ("duplicate", root)]) { file, _ in
            reads += 1
            return try Data(contentsOf: file)
        }
        try "We met Dana today.".write(to: note, atomically: true, encoding: .utf8)
        let names = try Knowledge.soundAlikes(["clause"], in: request.documents)
        #expect(names["clause"] == "Klaus")
        let hits = try Knowledge.search(["klaus"], in: request.documents, limit: 8)
        #expect(hits.map(\.source) == ["team: team"])
        #expect(reads == 1)
        #expect(!request.incomplete)
        let next = try Knowledge.readDocuments(in: [("team", root)])
        #expect(next.documents.map(\.text) == ["We met Dana today."])
    }

    @Test func skipsLinksPrivateFilesAndOversizedInputs() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = root.appendingPathComponent("allowed")
        let manager = FileManager.default
        try manager.createDirectory(at: dir, withIntermediateDirectories: false)
        let outside = root.appendingPathComponent("outside.txt")
        try Data("unrelated".utf8).write(to: outside)
        try manager.createSymbolicLink(at: dir.appendingPathComponent("alias.md"), withDestinationURL: outside)
        try manager.createSymbolicLink(at: dir.appendingPathComponent("folder"), withDestinationURL: root)
        for (name, text) in [(".hidden.md", "a"), ("huge.md", "absolutely too big"), ("file.log", "a"),
                             ("one.TXT", "safe"), ("two.md", "also")] {
            try Data(text.utf8).write(to: dir.appendingPathComponent(name))
        }
        var read = [String]()
        let result = try Knowledge.readDocuments(in: [("sample", dir)], maxFileBytes: 6, byteBudget: 7) { file, _ in
            read.append(file.lastPathComponent)
            return try Data(contentsOf: file)
        }
        #expect(read == ["one.TXT"])
        #expect(result.incomplete)
        #expect(result.documents.map(\.text) == ["safe"])
    }

    @Test func equalScoresKeepFolderThenFileOrderAndLimit() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["z.md", "a.md"] {
            try Data("sample text".utf8).write(to: root.appendingPathComponent(name))
        }
        let snapshot = try Knowledge.readDocuments(in: [("notes", root)])
        let files = [Knowledge.Document(label: "profile", name: "z", text: "sample text")] + snapshot.documents
        let top = try Knowledge.search(["sample"], in: files, limit: 2)
        #expect(top.map(\.source) == ["profile: z", "notes: a"])
        let limited = try Knowledge.readDocuments(in: [("notes", root)], maxFiles: 1)
        #expect(limited.documents.count == 1)
        #expect(limited.incomplete)
    }

    @Test func cancelledQueryDoesNotReadAnotherFile() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["first.md", "second.md"] {
            try Data("do not read twice".utf8).write(to: root.appendingPathComponent(name))
        }
        let task = Task {
            var count = 0
            do {
                _ = try Knowledge.readDocuments(in: [("notes", root)]) { file, _ in
                    count += 1
                    withUnsafeCurrentTask { $0?.cancel() }
                    return try Data(contentsOf: file)
                }
                Issue.record("Cancelled scan completed")
            } catch is CancellationError {}
            return count
        }
        #expect(try await task.value == 1)
    }
}
