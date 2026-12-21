import CryptoKit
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

    /// Reads a sealed JSON file.
    nonisolated static func load<T: Decodable>(_ type: T.Type, from file: URL?, key: SymmetricKey?) -> T? {
        guard let file, let sealed = try? Data(contentsOf: file), let data = open(sealed, key: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    nonisolated static func save<T: Encodable>(_ value: T, to file: URL?, key: SymmetricKey?) {
        guard let file, let data = try? JSONEncoder().encode(value), let sealed = seal(data, key: key) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? sealed.write(to: file, options: .atomic)
    }
}
