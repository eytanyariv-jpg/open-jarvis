#!/usr/bin/env swift
import AppKit
import Darwin
import Foundation

// swift scripts/install.swift <signed bundle | --check> <Applications directory>
let files = FileManager.default
let identifier = "local.jarvis.mac"

struct Refusal: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

func verify(_ bundle: URL) throws {
    let flags = try bundle.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    let info = bundle.appendingPathComponent("Contents/Info.plist")
    let executable = bundle.appendingPathComponent("Contents/MacOS/Jarvis")
    guard flags.isDirectory == true, flags.isSymbolicLink == false,
          let metadata = try? PropertyListSerialization.propertyList(from: Data(contentsOf: info), format: nil) as? [String: Any],
          metadata["CFBundleIdentifier"] as? String == identifier,
          metadata["CFBundleExecutable"] as? String == "Jarvis",
          files.isExecutableFile(atPath: executable.path) else {
        throw Refusal("Expected an Open Jarvis app at \(bundle.path). Leave other apps in place.")
    }
    let signature = Process()
    signature.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
    signature.arguments = ["--verify", "--deep", "--strict", "-R", "=identifier \"\(identifier)\"", bundle.path]
    try signature.run()
    signature.waitUntilExit()
    guard signature.terminationStatus == 0 else {
        throw Refusal("The signature at \(bundle.path) could not be verified.")
    }
}

func existingApp(_ target: URL) throws -> Bool {
    if (try? files.destinationOfSymbolicLink(atPath: target.path)) != nil {
        throw Refusal("Refusing to replace the link at \(target.path).")
    }
    guard files.fileExists(atPath: target.path) else { return false }
    try verify(target)
    let apps = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
    guard !apps.contains(where: { $0.bundleURL?.resolvingSymlinksInPath().path == target.path }) else {
        throw Refusal("Finish your work, quit Jarvis from the menu bar, then run setup again.")
    }
    return true
}

func install(_ input: String, into folder: URL) throws {
    let target = folder.appendingPathComponent("Jarvis.app", isDirectory: true)
    let updating = try existingApp(target)
    guard files.isWritableFile(atPath: folder.path) else {
        throw Refusal("Choose an existing installation folder you can write to.")
    }
    if input == "--check" { return }
    let source = URL(fileURLWithPath: input, isDirectory: true)
    guard source.resolvingSymlinksInPath().path != target.path else {
        throw Refusal("Choose a separate build or backup to install.")
    }
    try verify(source)

    // A sibling on the same volume makes both the exchange and a first install atomic.
    let stage = folder.appendingPathComponent(".open-jarvis-\(UUID().uuidString)", isDirectory: true)
    let copy = stage.appendingPathComponent("Jarvis.app", isDirectory: true)
    try files.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    var keepBackup = false
    defer { if !keepBackup { try? files.removeItem(at: stage) } }
    try files.copyItem(at: source, to: copy)
    try verify(copy)
    guard try existingApp(target) == updating else {
        throw Refusal("The destination changed while preparing the app. Please retry.")
    }
    let flag = updating ? RENAME_SWAP : RENAME_EXCL
    guard renamex_np(copy.path, target.path, UInt32(flag)) == 0 else {
        throw Refusal("Could not install Jarvis. \(String(cString: strerror(errno)))")
    }
    keepBackup = updating
    print("Installed \(target.path)")
    if updating { print("Previous version saved at \(copy.path)") }
}

do {
    guard CommandLine.arguments.count == 3 else {
        throw Refusal("Usage: swift scripts/install.swift <bundle or --check> <destination folder>")
    }
    let directory = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true).resolvingSymlinksInPath()
    try install(CommandLine.arguments[1], into: directory)
} catch {
    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
    exit(1)
}
