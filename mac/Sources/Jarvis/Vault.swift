import CryptoKit
import Darwin
import Foundation

/// Seals Jarvis's files on this Mac with the same local key as activity memory.
enum Vault {
    nonisolated static func seal(_ data: Data, key: SymmetricKey?) -> Data? {
        guard let key else { return nil }
        return try? AES.GCM.seal(data, using: key).combined
    }

    nonisolated static func open(_ data: Data, key: SymmetricKey?) -> Data? {
        guard let key, let box = try? AES.GCM.SealedBox(combined: data) else { return nil }
        return try? AES.GCM.open(box, using: key)
    }

    nonisolated static var folder: URL? {
        Settings.supportFolder
    }
}


/// An unreadable list is different from an empty one. Publish a new set of
/// rows only after its persistent subset has been written. Nonpersistent
/// activity can still run when a collection needs recovery.
struct StoredRows<Row: Codable & Equatable> {
    private let file: URL?
    private let key: SymmetricKey?
    private let name: String
    private let persistent: (Row) -> Bool
    private var original: Data?
    private(set) var values: [Row] = []
    private(set) var warning: String?
    private(set) var needsReload = false

    init(_ name: String, at file: URL?, key: SymmetricKey?, persistent: @escaping (Row) -> Bool = { _ in true }) {
        self.file = file
        self.name = name
        self.key = key
        self.persistent = persistent
        guard let file else { return } // Explicitly in memory.
        do {
            guard key != nil else { throw Failure.unreadable }
            guard let bytes = try Self.read(file) else { return }
            guard let json = Vault.open(bytes, key: key) else { throw Failure.unreadable }
            let decoded = try JSONDecoder().decode([Row].self, from: json)
            guard decoded.allSatisfy(persistent) else { throw Failure.unreadable }
            values = decoded
            original = bytes
        } catch {
            needsReload = true
            warning = "Can’t read \(name). Check file access and your vault key, then reopen Jarvis."
        }
    }

    private enum Failure: Error { case unreadable, busy, changed, write }

    /// Refuse special files and links, including dangling links.
    private static func read(_ url: URL) throws -> Data? {
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch CocoaError.fileNoSuchFile {
            return nil
        }
        guard attributes[.type] as? FileAttributeType == .typeRegular else { throw Failure.unreadable }
        return try Data(contentsOf: url)
    }

    @discardableResult
    mutating func replace(with next: [Row]) -> Bool {
        guard let file else {
            values = next
            return true
        }
        let saved = next.filter(persistent)
        if saved == values.filter(persistent) {
            values = next
            return true
        }
        guard !needsReload else { return false }
        do {
            let directory = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let json = try JSONEncoder().encode(saved)
            guard let encoded = Vault.seal(json, key: key) else { throw Failure.write }

            // A stable sibling lock covers the comparison and the atomic rename.
            // Never wait on another copy of the app on the UI thread.
            let lock = directory.appendingPathComponent(".open-jarvis.lock")
            let handle = open(lock.path, O_CREAT | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard handle >= 0 else { throw Failure.write }
            defer { close(handle) }
            guard flock(handle, LOCK_EX | LOCK_NB) == 0 else { throw Failure.busy }
            guard try Self.read(file) == original else { throw Failure.changed }
            try encoded.write(to: file, options: .atomic)
            original = encoded
            values = next
            warning = nil
            return true
        } catch Failure.changed {
            needsReload = true
            warning = "Saved \(name) changed elsewhere. Reopen Jarvis to load the latest copy."
        } catch Failure.busy {
            warning = "Another save is in progress. Try again."
        } catch {
            warning = "Can’t save \(name). Check free space and file access, then try again."
        }
        return false
    }
}
