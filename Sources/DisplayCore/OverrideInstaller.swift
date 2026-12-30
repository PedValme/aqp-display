import CryptoKit
import Darwin
import Foundation

public protocol OverrideInstaller {
    func install(_ displayOverride: DisplayOverride) throws
    func undo(vendor: UInt32, product: UInt32) throws
}

public struct OverrideBackup: Equatable {
    public let displayOverride: DisplayOverride?
    let url: URL
    let data: Data?
}

public struct SystemOverrideInstaller: OverrideInstaller {
    // Leave room for Base64 and the shell script in the administrator command's argv.
    private static let maximumPlistBytes = 128 * 1024

    public static var defaultBackupDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "aqp-display/overrides", directoryHint: .isDirectory)
    }

    private let overrideDirectory: URL
    private let backupDirectory: URL
    private let runPrivileged: (String) throws -> Void

    public init(backupDirectory: URL = Self.defaultBackupDirectory) {
        self.init(overrideDirectory: systemOverrideDirectory, backupDirectory: backupDirectory,
                  runPrivileged: runAdministratorScript)
    }

    init(overrideDirectory: URL, backupDirectory: URL, runPrivileged: @escaping (String) throws -> Void) {
        self.overrideDirectory = overrideDirectory
        self.backupDirectory = backupDirectory
        self.runPrivileged = runPrivileged
    }

    public func install(_ displayOverride: DisplayOverride) throws {
        let vendor = displayOverride.vendor
        let product = displayOverride.product
        let prefix = backupPrefix(vendor: vendor, product: product)
        let target = overridePath(vendor: vendor, product: product, in: overrideDirectory)
        try withLock(prefix: prefix) {
            let existing = try overrideFileData(at: target)
            let proposed: DisplayOverride
            if let existing {
                let installed = try DisplayOverride(propertyList: existing)
                guard installed.vendor == vendor, installed.product == product else {
                    throw OverrideFormatError.displayIDMismatch(target)
                }
                if OverrideDiff(installed: installed.entries, proposed: displayOverride.entries).isEmpty { return }
                proposed = installed.replacingEntries(with: displayOverride.entries)
            } else {
                proposed = DisplayOverride(vendor: vendor, product: product, entries: displayOverride.entries)
            }
            let data = try proposed.propertyListData()
            try validatePlistSize(data)
            let backup = try saveBackup(existing, prefix: prefix)
            do {
                try installFile(data, to: target, afterCheck: checkTarget(target, matches: existing))
            } catch {
                // Drop the backup if the target did not change or holds bytes from another writer. Keep it if our write
                // took effect, the target is gone (install unlinks it when it cannot set the owner) or it is unreadable.
                if case let .success(current) = Result(catching: { try overrideFileData(at: target) }),
                   current == existing || (current != nil && current != data) {
                    try? FileManager.default.removeItem(at: backup)
                }
                throw error
            }
        }
    }

    public func undo(vendor: UInt32, product: UInt32) throws {
        let prefix = backupPrefix(vendor: vendor, product: product)
        let target = overridePath(vendor: vendor, product: product, in: overrideDirectory)
        // A display without history does not need a backup directory or lock file.
        guard try newestBackup(prefix: prefix) != nil else { throw OverrideHistoryError.nothingToUndo }
        try withLock(prefix: prefix) {
            guard let backup = try newestBackup(prefix: prefix) else { throw OverrideHistoryError.nothingToUndo }
            let previous = try readBackup(at: backup.url, vendor: vendor, product: product).data
            let current = try overrideFileData(at: target)
            let archive = backupDirectory.appending(path: "undone", directoryHint: .isDirectory)
                .appending(path: "\(backup.url.deletingPathExtension().lastPathComponent)-\(UUID().uuidString)",
                           directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            if previous != current {
                let redo = archive.appending(path: "redo.plist")
                if let current { try writeOverrideAtomically(current, to: redo) }
                let check = checkTarget(target, matches: current)
                do {
                    if let previous {
                        try installFile(previous, to: target, afterCheck: check)
                    } else {
                        try removeFile(at: target, afterCheck: check)
                    }
                } catch {
                    if (try? (overrideFileData(at: target) == current)) == true {
                        try? FileManager.default.removeItem(at: archive)
                    }
                    throw error
                }
            }
            // Consume the entry after restoring it. On failure it remains available for a retry.
            try FileManager.default.moveItem(at: backup.url, to: archive.appending(path: backup.url.lastPathComponent))
        }
    }

    public func undoBackup(vendor: UInt32, product: UInt32) throws -> OverrideBackup? {
        guard let backup = try newestBackup(prefix: backupPrefix(vendor: vendor, product: product)) else { return nil }
        return try readBackup(at: backup.url, vendor: vendor, product: product)
    }

    private func readBackup(at url: URL, vendor: UInt32, product: UInt32) throws -> OverrideBackup {
        if url.pathExtension == "absent" {
            return OverrideBackup(displayOverride: nil, url: url, data: nil)
        }
        let data = try Data(contentsOf: url)
        try validatePlistSize(data)
        guard let restored = try? DisplayOverride(propertyList: data) else {
            throw OverrideHistoryError.invalidBackup(url)
        }
        guard restored.vendor == vendor, restored.product == product else {
            throw OverrideFormatError.displayIDMismatch(url)
        }
        return OverrideBackup(displayOverride: restored, url: url, data: data)
    }

    private func validatePlistSize(_ data: Data) throws {
        guard data.count <= Self.maximumPlistBytes else {
            throw OverrideFormatError.propertyListTooLarge(maximumBytes: Self.maximumPlistBytes)
        }
    }

    private func checkTarget(_ target: URL, matches expected: Data?) -> String {
        let destination = shellQuote(target.path)
        let matches: String
        if let expected {
            let digest = SHA256.hash(data: expected).map { String(format: "%02x", $0) }.joined()
            matches = "[ -f \(destination) ] && hash=$(/usr/bin/shasum -a 256 < \(destination)) "
                + "&& [ \"${hash%% *}\" = \(shellQuote(digest)) ]"
        } else {
            matches = "[ ! -e \(destination) ]"
        }
        // Recheck the bytes after the administrator prompt, since other apps do not take our lock.
        return "[ ! -L \(destination) ] && \(matches) || { "
            + "/bin/echo 'The override changed while waiting for approval. Try again.' >&2; exit 1; }; "
    }

    private func installFile(_ data: Data, to target: URL, afterCheck check: String) throws {
        let directory = shellQuote(target.deletingLastPathComponent().path)
        let destination = shellQuote(target.path)
        // macOS install uses a temporary file and renames it over an existing target.
        try runPrivileged("""
            \(check)
            /bin/mkdir -p -m 0755 \(directory) && [ ! -d \(destination) ] || exit 1
            umask 077
            staging=$(/usr/bin/mktemp -d /tmp/aqp-display-XXXXXX) || exit 1
            trap '/bin/rm -rf "$staging"' EXIT
            trap 'exit 1' HUP INT TERM
            printf '%s' \(shellQuote(data.base64EncodedString())) | /usr/bin/base64 -D > "$staging/override.plist" || exit 1
            /usr/bin/install -o root -g wheel -m 0644 "$staging/override.plist" \(destination)
            """)
    }

    private func removeFile(at target: URL, afterCheck check: String) throws {
        try runPrivileged(check + "/bin/rm -f \(shellQuote(target.path))")
    }

    private func backupPrefix(vendor: UInt32, product: UInt32) -> String {
        "\(String(vendor, radix: 16))-\(String(product, radix: 16))-"
    }

    private func saveBackup(_ data: Data?, prefix: String) throws -> URL {
        let now = UInt64(Date.now.timeIntervalSince1970 * 1_000_000)
        let latest = try newestBackup(prefix: prefix)?.timestamp ?? 0
        guard latest < UInt64.max else { throw CocoaError(.fileWriteFileExists) }
        let timestamp = max(now, latest + 1)
        let fileExtension = data == nil ? "absent" : "plist"
        let url = backupDirectory.appending(path: "\(prefix)\(timestamp).\(fileExtension)")
        try writeOverrideAtomically(data ?? Data(), to: url)
        return url
    }

    private func newestBackup(prefix: String) throws -> (timestamp: UInt64, url: URL)? {
        let candidates: [URL]
        do {
            candidates = try FileManager.default.contentsOfDirectory(at: backupDirectory,
                                                                     includingPropertiesForKeys: [.isRegularFileKey])
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
        let backups = try candidates.compactMap { url -> (timestamp: UInt64, url: URL)? in
            let name = url.deletingPathExtension().lastPathComponent
            guard url.pathExtension == "plist" || url.pathExtension == "absent", name.hasPrefix(prefix),
                  let timestamp = UInt64(name.dropFirst(prefix.count)),
                  try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { return nil }
            return (timestamp, url)
        }
        return backups.max { ($0.timestamp, $0.url.lastPathComponent) < ($1.timestamp, $1.url.lastPathComponent) }
    }

    private func withLock<T>(prefix: String, _ action: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: backupDirectory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let lock = backupDirectory.appending(path: ".\(prefix)lock")
        let descriptor = open(lock.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { _ = close(descriptor) }
        while flock(descriptor, LOCK_EX) != 0 {
            guard errno == EINTR else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        }
        return try action()
    }
}

enum OverrideHistoryError: LocalizedError, Equatable {
    case nothingToUndo
    case invalidBackup(URL)

    var errorDescription: String? {
        switch self {
        case .nothingToUndo: "Nothing to undo. No override history exists for this display."
        case let .invalidBackup(url): "The backup at \(url.path) is not a valid display override property list."
        }
    }
}

func shellQuote(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

private func runAdministratorScript(_ command: String) throws {
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/osascript")
    // Pass the shell command as data to AppleScript to avoid a second layer of path escaping.
    process.arguments = ["-e", "on run argv", "-e", "do shell script (item 1 of argv) with administrator privileges",
                         "-e", "end run", command]
    let output = Pipe()
    process.standardOutput = output
    process.standardError = output
    try process.run()
    let message = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw OverrideInstallationError(status: process.terminationStatus, message: message)
    }
}

public struct OverrideInstallationError: LocalizedError {
    let status: Int32
    let message: String

    public var isCancelled: Bool { message.hasSuffix(" (-128)") }

    public var errorDescription: String? {
        message.isEmpty ? "Administrator command failed (status \(status))." : message
    }

    public var displayMessage: String {
        let prefix = #"^(?:[0-9]+:[0-9]+: )?execution error:\s*"#
        guard let range = message.range(of: prefix, options: .regularExpression) else {
            return localizedDescription
        }
        let detail = String(message[range.upperBound...])
            .replacingOccurrences(of: #"\s+\(-?[0-9]+\)$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return detail.isEmpty ? "Administrator command failed (status \(status))." : detail
    }
}
