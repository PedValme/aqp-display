import CryptoKit
import Darwin
import Foundation

public struct ScalePreferences {
    public static var defaultURL: URL {
        URL.applicationSupportDirectory.appending(path: "aqp-display/preferences.json")
    }

    private let file: ScaleFile<ScaleSelection>

    public init(url: URL = ScalePreferences.defaultURL) {
        file = ScaleFile(url: url)
    }

    public func savedScale(for display: DisplayInfo) throws -> PointsSize? {
        try savedSelection(for: display)?.size
    }

    public func savedSelection(for display: DisplayInfo) throws -> ScaleSelection? {
        try file.load()[display.preferenceKey]
    }

    public func save(_ size: PointsSize, for display: DisplayInfo) throws {
        try save(ScaleSelection(size: size), for: display, applying: {})
    }

    func save(_ selection: ScaleSelection, for display: DisplayInfo, applying change: () throws -> Void) throws {
        try file.withLock(creating: true) {
            var scales = try file.load()
            scales[display.preferenceKey] = selection
            try file.replace(scales, beforeReplacing: change)
        }
    }

    func withSavedScales<T>(dryRun: Bool, _ action: ([String: ScaleSelection]) -> T) throws -> T {
        if dryRun { return action(try file.load()) }
        return try file.withLock(creating: false) { action(try file.load()) }
    }
}

struct ScaleFile<Value: Codable> {
    let url: URL

    func withLock<T>(creating: Bool, _ action: () throws -> T) throws -> T {
        if creating {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }

        // Keep the lock at a stable path while the JSON file is replaced.
        let flags = O_RDWR | O_CLOEXEC | (creating ? O_CREAT : 0)
        let descriptor = try url.appendingPathExtension("lock").withUnsafeFileSystemRepresentation { path in
            guard let path else { throw CocoaError(.fileWriteInvalidFileName) }
            let descriptor = open(path, flags, 0o600)
            if descriptor < 0, creating || errno != ENOENT {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            return descriptor
        }
        guard descriptor >= 0 else { return try action() }
        defer { _ = close(descriptor) }
        while flock(descriptor, LOCK_EX) != 0 {
            guard errno == EINTR else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        }
        return try action()
    }

    func load() throws -> [String: Value] {
        do {
            return try JSONDecoder().decode([String: Value].self, from: Data(contentsOf: url))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return [:]
        }
    }

    func replace(_ scales: [String: Value], beforeReplacing change: () throws -> Void = {}) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let temporary = url.deletingLastPathComponent()
            .appending(path: ".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try encoder.encode(scales).write(to: temporary, options: .withoutOverwriting)

        try change()
        // Both paths are in the same directory, so readers see either complete file.
        guard rename(temporary.path, url.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }
}

extension DisplayInfo {
    var preferenceKey: String {
        let key = "\(vendor)-\(product)-\(serial)"
        // Only identical displays online together need the port: a lone display keeps its key on any port.
        guard hasDuplicateIdentity == true, let location, !location.isEmpty else { return key }
        let suffix = SHA256.hash(data: Data(location.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return "\(key)@\(suffix)"
    }
}
