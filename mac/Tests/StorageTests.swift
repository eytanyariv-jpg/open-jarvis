import CryptoKit
import Darwin
import Foundation
import Testing
@testable import Jarvis

@Suite @MainActor
struct StorageTests {
    private let directory: URL
    private let key = SymmetricKey(size: .bits256)

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }

    private func file(_ name: String) -> URL { directory.appendingPathComponent(name) }
    private func cleanup() { try? FileManager.default.removeItem(at: directory) }

    @Test func existingEncryptedDataRequiresItsMatchingKey() throws {
        defer { cleanup() }
        let profile = file("profile")
        #expect(ActivityMemory.canInitialize(in: profile))
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: false)
        try Data().write(to: profile.appendingPathComponent("help.txt"))
        #expect(ActivityMemory.canInitialize(in: profile))
        for path in ["notes.sealed", "todos.sealed", "decks.sealed", "activity/2026-01-01.sealed", "log/2026-01-01.log"] {
            let url = profile.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("existing".utf8).write(to: url)
            #expect(!ActivityMemory.canInitialize(in: profile))
            try FileManager.default.removeItem(at: url)
        }
    }

    @Test func activityFileRemainsAvailableAfterAnInterruptedSave() throws {
        defer { cleanup() }
        let history = file("day.sealed")
        let now = Date()
        let sample = ActivityMemory.Span(app: "Text editor", title: "Draft", start: now, end: now)
        var first = StoredRows<ActivityMemory.Span>("history", at: history, key: key)
        let created = first.replace(with: [sample])
        try #require(created)
        let saved = try Data(contentsOf: history)
        var locked = StoredRows<ActivityMemory.Span>("history", at: history, key: nil)
        #expect(locked.needsReload)
        let replaced = locked.replace(with: [sample])
        #expect(!replaced)
        #expect(try Data(contentsOf: history) == saved)
        let reopened = StoredRows<ActivityMemory.Span>("history", at: history, key: key)
        #expect(reopened.values == [sample])
    }

    @Test func existingKeyIsNeverReinitialized() throws {
        defer { cleanup() }
        let url = file("vault.key")
        let incomplete = Data("incomplete".utf8)
        try incomplete.write(to: url)
        let result = ActivityMemory.readOrCreateKey(at: url) {
            Issue.record("The file already exists")
            return key
        }
        #expect(result == nil)
        #expect(try Data(contentsOf: url) == incomplete)
    }

    @Test func firstStartPublishesOnlyACompleteOwnerOnlyKey() throws {
        defer { cleanup() }
        let url = file("vault.key")
        #expect(ActivityMemory.readOrCreateKey(at: url, initial: { nil }) == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(ActivityMemory.readOrCreateKey(at: url, initial: { key }) == key)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
        #expect(ActivityMemory.readOrCreateKey(at: url, initial: { nil }) == key)
    }

    @Test func concurrentFirstLaunchKeepsTheFirstCompleteFile() throws {
        defer { cleanup() }
        let url = file("vault.key")
        let other = SymmetricKey(size: .bits256)
        let result = ActivityMemory.readOrCreateKey(at: url) {
            _ = ActivityMemory.readOrCreateKey(at: url, initial: { other })
            return key
        }
        #expect(result == other)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["vault.key"])
    }

    @Test func unreadableRowsStayUntouchedEvenWhenLegacyNotesExist() throws {
        defer { cleanup() }
        let url = file("notes.sealed")
        let old = file("notes.json")
        let saved = JarvisNotes(file: url, key: key)
        try saved.write(title: "A", text: "Original")
        let original = try Data(contentsOf: url)
        let legacy = try JSONEncoder().encode([JarvisNotes.Note(title: "B", text: "Legacy")])
        try legacy.write(to: old)
        for unavailable in [nil, SymmetricKey(size: .bits256)] {
            let notes = JarvisNotes(file: url, key: unavailable)
            #expect(notes.warning != nil)
            #expect(throws: ActionError.self) { try notes.write(title: "A", text: "New") }
            #expect(try Data(contentsOf: old) == legacy)
            #expect(try Data(contentsOf: url) == original)
        }
        let migrated = JarvisNotes(file: url, key: key)
        #expect(migrated.notes.map(\.title) == ["B", "A"])
        #expect(!FileManager.default.fileExists(atPath: old.path))
        try legacy.write(to: old)
        #expect(JarvisNotes(file: url, key: key).notes == migrated.notes)
        #expect(!FileManager.default.fileExists(atPath: old.path))
    }

    @Test func failedMigrationKeepsPlainFileAndRetriesAfterUnlock() throws {
        defer { cleanup() }
        let url = file("notes.sealed")
        let old = file("notes.json")
        let record = JarvisNotes.Note(title: "Minutes", text: "Review the draft")
        let legacy = try JSONEncoder().encode([record])
        try legacy.write(to: old)
        let lock = open(file(".open-jarvis.lock").path, O_CREAT | O_WRONLY, 0o600)
        try #require(lock >= 0)
        defer { close(lock) }
        try #require(flock(lock, LOCK_EX | LOCK_NB) == 0)
        let notes = JarvisNotes(file: url, key: key)
        #expect(notes.warning != nil)
        #expect(notes.notes.isEmpty)
        #expect(try Data(contentsOf: old) == legacy)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        try #require(flock(lock, LOCK_UN) == 0)
        #expect(JarvisNotes(file: url, key: key).notes == [record])
        #expect(!FileManager.default.fileExists(atPath: old.path))
    }

    @Test func staleWriterCannotEraseANewOrChangedFile() throws {
        defer { cleanup() }
        let url = file("notes.sealed")
        let existing = JarvisNotes(file: url, key: key)
        let stale = JarvisNotes(file: url, key: key)
        let row = try existing.write(title: "Procedure", text: "First version")
        #expect(throws: ActionError.self) { try stale.write(title: "B", text: "Lost update") }
        let copy = JarvisNotes(file: url, key: key)
        try existing.write(title: "Procedure", text: "Second version", replacing: true)
        copy.remove(row.id)
        #expect(copy.warning != nil)
        #expect(copy.notes == [row])
        #expect(throws: ActionError.self) { try copy.forgetLast() }
        let latest = JarvisNotes(file: url, key: key)
        #expect(latest.notes.count == 1)
        #expect(latest.notes.first?.text == "Second version")
    }

    @Test func brokenOrUnsupportedFilesNeverBecomeEmptyLists() throws {
        defer { cleanup() }
        let url = file("todos.sealed")
        let unknown = try #require(Vault.seal(Data("{}".utf8), key: key))
        for original in [Data(), Data("truncated".utf8), unknown] {
            try original.write(to: url)
            let tasks = JarvisTasks(file: url, key: key)
            #expect(tasks.warning != nil)
            #expect(tasks.add(.todo, "Replace", state: .waiting) == nil)
            tasks.add(.voice, "This session only")
            tasks.add(.transcript, "Temporary", state: .done)
            tasks.clearFinished()
            #expect(tasks.items.map(\.title) == ["This session only"])
            #expect(try Data(contentsOf: url) == original)
        }
    }

    @Test func noTaskOrCardProgressIsPublishedAfterAFailedSave() throws {
        defer { cleanup() }
        let taskURL = file("todos.sealed")
        let tasks = JarvisTasks(file: taskURL, key: key)
        let id = try #require(tasks.add(.todo, "Call", state: .waiting, detail: "Tomorrow"))
        let deckURL = file("decks.sealed")
        let decks = StudyDecks(file: deckURL, key: key)
        try #require(decks.keep(deck: "History", [.init(front: "Year", back: "2020")]))
        let previous = decks.cards
        let other = Data("external change".utf8)
        try other.write(to: taskURL)
        try other.write(to: deckURL)
        tasks.update(id, state: .done)
        tasks.remove(id)
        #expect(tasks.items.first?.state == .waiting)
        #expect(tasks.items.first?.detail == "Tomorrow")
        #expect(!decks.record(deck: "History", front: "Year", knew: true))
        decks.forget(deck: "History")
        #expect(decks.cards == previous)
        #expect(tasks.warning != nil && decks.warning != nil)
        #expect(try Data(contentsOf: taskURL) == other)
        #expect(try Data(contentsOf: deckURL) == other)
    }

    @Test func symlinksAndRemovedFilesAreLeftAlone() throws {
        defer { cleanup() }
        let url = file("notes.sealed")
        let other = file("outside")
        let notes = JarvisNotes(file: url, key: key)
        try notes.write(title: "Original", text: "Note")
        try FileManager.default.moveItem(at: url, to: other)
        #expect(throws: ActionError.self) { try notes.write(title: "New", text: "Note") }
        #expect(!FileManager.default.fileExists(atPath: url.path))
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: other)
        let linked = JarvisNotes(file: url, key: key)
        #expect(linked.warning != nil)
        #expect(throws: ActionError.self) { try linked.write(title: "X", text: "Y") }
        #expect(JarvisNotes(file: other, key: key).notes == notes.notes)
    }
}
