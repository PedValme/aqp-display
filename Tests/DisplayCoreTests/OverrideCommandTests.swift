@testable import aqp_display
@testable import DisplayCore
import Foundation
import Testing

private let vendor: UInt32 = 0x4c2d
private let product: UInt32 = 0x773c

@MainActor
private final class OverrideCLI {
    let installer: any OverrideInstaller
    var installed: DisplayOverride?
    var answer: String?
    var output: [String] = []
    var errors: [String] = []
    var reads = 0

    init(installer: any OverrideInstaller, installed: DisplayOverride? = nil) {
        self.installer = installer
        self.installed = installed
    }

    @discardableResult
    func run(_ arguments: String...) throws -> Int32 {
        output = []
        errors = []
        return try runOverride(arguments, displays: {
            [DisplayInfo(id: 15, name: "Odyssey", vendor: vendor, product: product, serial: 0,
                         isMain: true, isBuiltin: false, currentMode: nil, modes: [])]
        }, nativePixelSize: { _ in (5120, 1440) }, loadInstalled: { vendorID, productID in
            #expect(vendorID == vendor)
            #expect(productID == product)
            return installed
        }, installer: installer, readLine: {
            reads += 1
            return answer
        }, writeLine: { output.append($0) }, writeError: { errors.append($0) })
    }
}

private final class FakeOverrideInstaller: OverrideInstaller {
    enum Call: Equatable {
        case install(DisplayOverride)
        case undo(UInt32, UInt32)
    }

    private(set) var calls: [Call] = []

    func install(_ displayOverride: DisplayOverride) throws { calls.append(.install(displayOverride)) }
    func undo(vendor: UInt32, product: UInt32) throws { calls.append(.undo(vendor, product)) }
}

@Test @MainActor func overrideCLIConfirmsChangesAndSkipsAnUnchangedList() throws {
    let fake = FakeOverrideInstaller()
    let cli = OverrideCLI(installer: fake)
    let planned = DisplayOverride(vendor: vendor, product: product, entries: [OverrideEntry(width: 2560, height: 720)])

    cli.answer = " Y "
    #expect(try cli.run("install", "main", "--min", "2560", "--max", "2560") == 0)
    #expect(fake.calls == [.install(planned)])
    #expect(cli.output.last == "Reconnect the display or log out and in for macOS to read it.")
    #expect(cli.errors.isEmpty)

    cli.installed = planned
    try cli.run("install", "15", "--min", "2560", "--max", "2560", "--yes")
    #expect(cli.output.last == "The installed scale list is already up to date.")
    #expect(fake.calls == [.install(planned)])

    try cli.run("undo", "main", "--yes")
    #expect(cli.reads == 1)
    #expect(fake.calls == [.install(planned), .undo(vendor, product)])
}

@Test(arguments: [nil, "", "n"] as [String?])
@MainActor func overrideCLICancelsWithAnErrorAndExitStatusOne(answer: String?) throws {
    let fake = FakeOverrideInstaller()
    let cli = OverrideCLI(installer: fake)
    cli.answer = answer
    #expect(try cli.run("install", "odyssey", "--min", "2560", "--max", "2560") == 1)
    #expect(cli.output.last == "Install? [y/N]")
    #expect(cli.errors == ["Cancelled."])
    #expect(try cli.run("undo", "main") == 1)
    #expect(cli.output.last == "Undo? [y/N]")
    #expect(cli.errors == ["Cancelled."])
    #expect(cli.reads == 2)
    #expect(fake.calls.isEmpty)
}

@Test @MainActor func overrideCLIIncludesRemovalCountInTheInstallPrompt() throws {
    let fake = FakeOverrideInstaller()
    let cli = OverrideCLI(installer: fake, installed: DisplayOverride(vendor: vendor, product: product, entries: [
        OverrideEntry(width: 3200, height: 900),
        OverrideEntry(width: 3328, height: 936),
    ]))
    #expect(try cli.run("install", "main", "--min", "2560", "--max", "2560") == 1)
    #expect(cli.output.last == "This removes 2 installed scales. Install? [y/N]")
    #expect(fake.calls.isEmpty)
}

@Test @MainActor func overrideCLIShowsAndExportsTheDiffWithoutInstalling() throws {
    let fake = FakeOverrideInstaller()
    let cli = OverrideCLI(installer: fake)
    try cli.run("show", "odyssey")
    #expect(cli.output.first?.contains("no override at") == true)
    cli.installed = try DisplayOverride(propertyList: originalOverride())
    try cli.run("show", "odyssey")
    #expect(cli.output.first?.contains("override exists at") == true)
    #expect(cli.output.contains("1 entry, 3200x900 to 3200x900."))
    #expect(cli.output.last == "Other keys: DisplayProductName, Metadata")

    try withOverrideTestDirectory { directory in
        let output = directory.appending(path: "scale list.plist")
        try cli.run("plan", "odyssey", "--min", "2559", "--max", "2580", "--step", "4",
                    "--hidpi-from", "2568", "--hidpi-step", "8", "--out", output.path)
        #expect(cli.output.contains("Added: 7, removed: 1."))
        #expect(cli.output.contains("  + 2576x725 (HiDPI)"))
        #expect(cli.output.contains("  - 3200x900 (plain)"))
        #expect(cli.output.contains("Other keys: DisplayProductName, Metadata"))
        let exported = try DisplayOverride(propertyList: Data(contentsOf: output))
        #expect(exported.vendor == vendor && exported.product == product && exported.entries.count == 7)
        #expect(exported.otherKeys == ["DisplayProductName", "Metadata"])
        #expect(fake.calls.isEmpty)
        #expect(cli.reads == 0)
    }

    #expect(throws: UsageError.self) { try cli.run("show", "main", "--out", "unexpected.plist") }
    #expect(throws: UsageError.self) { try cli.run("plan", "main", "--yes") }
    #expect(throws: UsageError.self) { try cli.run("install", "main", "--step", "0") }
}

@Test @MainActor func overrideCLIWalksTheHistoryAndSavesTheReplacedBytesBeforeEachUndo() throws {
    try withOverrideTestDirectory { directory in
        let harness = InstallerHarness(directory: directory)
        let cli = OverrideCLI(installer: harness.installer)
        let original = try originalOverride()
        try harness.writeOverride(original)

        try cli.run("install", "main", "--min", "2560", "--max", "2560", "--yes")
        let firstInstallation = try Data(contentsOf: harness.target)
        #expect(harness.backupsAtCopy == [[original]])
        #expect(try DisplayOverride(propertyList: firstInstallation).entries.map(\.width) == [2560])

        try cli.run("install", "main", "--min", "2592", "--max", "2592", "--yes")
        #expect(harness.backupsAtCopy.last == [original, firstInstallation])
        let secondInstallation = try Data(contentsOf: harness.target)
        #expect(try DisplayOverride(propertyList: secondInstallation).entries.map(\.width) == [2592])
        try Data("unrelated".utf8).write(to: harness.backups.appending(path: "4c2d-773d-18446744073709551615.plist"))

        try cli.run("undo", "main", "--yes")
        #expect(try Data(contentsOf: harness.target) == firstInstallation)
        #expect(try harness.savedBackups() == [original])
        #expect(harness.redoAtMutation.last == [secondInstallation])
        #expect(try harness.consumedBackups() == [firstInstallation])

        try cli.run("undo", "main", "--yes")
        #expect(try Data(contentsOf: harness.target) == original)
        #expect(try harness.savedBackups().isEmpty)
        #expect(Set(harness.redoAtMutation.last ?? []) == [firstInstallation, secondInstallation])
        #expect(try Set(harness.consumedBackups()) == [original, firstInstallation])

        #expect(throws: OverrideHistoryError.nothingToUndo) { try cli.run("undo", "main", "--yes") }
        #expect(try Data(contentsOf: harness.target) == original)
        #expect(harness.commands.count == 4)
        let destination = shellQuote(harness.target.path)
        let vendorDirectory = shellQuote(harness.target.deletingLastPathComponent().path)
        let userDirectoryPrefix = shellQuote(directory.path).dropLast()
        for command in harness.commands {
            #expect(command.hasSuffix("/usr/bin/install -o root -g wheel -m 0644 \"$staging/override.plist\" \(destination)"))
            #expect(command.contains("staging=$(/usr/bin/mktemp -d /tmp/aqp-display-XXXXXX)"))
            #expect(command.contains("/usr/bin/shasum -a 256 < \(destination)"))
            let withoutTargetPaths = command.replacingOccurrences(of: destination, with: "")
                .replacingOccurrences(of: vendorDirectory, with: "")
            #expect(!withoutTargetPaths.contains(userDirectoryPrefix))
        }
        #expect(try harness.stagedFiles().isEmpty)
    }
}

@Test @MainActor func overrideCLIFirstInstallCanBeUndoneToAnAbsentOverride() throws {
    try withOverrideTestDirectory { directory in
        let harness = InstallerHarness(directory: directory)
        let cli = OverrideCLI(installer: harness.installer)
        try cli.run("install", "main", "--min", "2560", "--max", "2560", "--yes")
        let installed = try Data(contentsOf: harness.target)
        #expect(harness.backupsAtCopy == [[]])
        #expect(harness.absentMarkersAtMutation == [1])
        try cli.run("undo", "main", "--yes")
        #expect(harness.commands.count == 2)
        #expect(harness.commands.last?.hasSuffix("/bin/rm -f \(shellQuote(harness.target.path))") == true)
        #expect(harness.redoAtMutation.last == [installed])
        #expect(!FileManager.default.fileExists(atPath: harness.target.path))
        #expect(try harness.activeBackups().isEmpty)
        #expect(throws: OverrideHistoryError.nothingToUndo) { try cli.run("undo", "main", "--yes") }
    }
}

@Test @MainActor func overrideCLIWithoutHistoryLeavesTheExistingOverrideUntouched() throws {
    try withOverrideTestDirectory { directory in
        let harness = InstallerHarness(directory: directory)
        let cli = OverrideCLI(installer: harness.installer)
        let original = try originalOverride()
        try harness.writeOverride(original)

        #expect(throws: OverrideHistoryError.nothingToUndo) { try cli.run("undo", "main", "--yes") }
        #expect(try Data(contentsOf: harness.target) == original)
        #expect(!FileManager.default.fileExists(atPath: harness.backups.path))
        #expect(harness.commands.isEmpty)
    }
}

@Test @MainActor func overrideInstallationOnlyChangesScaleResolutions() throws {
    try withOverrideTestDirectory { directory in
        let harness = InstallerHarness(directory: directory)
        let cli = OverrideCLI(installer: harness.installer)
        let original = try originalOverride()
        try harness.writeOverride(original)

        try cli.run("install", "main", "--min", "2560", "--max", "2560", "--yes")

        var expected = try #require(PropertyListSerialization.propertyList(from: original, format: nil) as? [String: Any])
        expected["scale-resolutions"] = [OverrideEntry(width: 2560, height: 720).data]
        let data = try Data(contentsOf: harness.target)
        let installed = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? NSDictionary)
        #expect(installed.isEqual(to: expected))
    }
}

@Test @MainActor func failedOverrideInstallationKeepsThePreviousBackup() throws {
    try withOverrideTestDirectory { directory in
        let harness = InstallerHarness(directory: directory)
        let cli = OverrideCLI(installer: harness.installer)
        let previous = try originalOverride()
        try harness.writeOverride(previous)
        try cli.run("install", "main", "--min", "2560", "--max", "2560", "--yes")
        let installed = try Data(contentsOf: harness.target)

        harness.failCopy = true
        #expect(throws: CopyCancelled.self) { try cli.run("install", "main", "--min", "2592", "--max", "2592", "--yes") }
        #expect(try Data(contentsOf: harness.target) == installed)
        #expect(try harness.savedBackups() == [previous])
        #expect(try harness.stagedFiles().isEmpty)
    }
}

@Test @MainActor func rejectedOverrideInstallDoesNotCreateUndoHistoryForAnExternalChange() throws {
    try withOverrideTestDirectory { directory in
        let harness = InstallerHarness(directory: directory)
        let cli = OverrideCLI(installer: harness.installer)
        let original = try originalOverride()
        try harness.writeOverride(original)
        try cli.run("install", "main", "--min", "2560", "--max", "2560", "--yes")

        let changed = Data("changed during approval".utf8)
        harness.beforeCommand = { [target = harness.target] in try changed.write(to: target) }
        #expect(throws: OverrideScriptFailure(status: 1, message: "The override changed while waiting for approval. Try again.")) {
            try cli.run("install", "main", "--min", "2592", "--max", "2592", "--yes")
        }
        #expect(try Data(contentsOf: harness.target) == changed)
        #expect(try harness.savedBackups() == [original])
        #expect(try harness.stagedFiles().isEmpty)
    }
}

@Test @MainActor func failedOverrideInstallKeepsBackupWhenProposedBytesWereWritten() throws {
    try withOverrideTestDirectory { directory in
        let harness = InstallerHarness(directory: directory)
        let cli = OverrideCLI(installer: harness.installer)
        let original = try originalOverride()
        try harness.writeOverride(original)
        harness.afterCommand = { throw CopyCancelled() }

        #expect(throws: CopyCancelled.self) {
            try cli.run("install", "main", "--min", "2560", "--max", "2560", "--yes")
        }
        #expect(try Data(contentsOf: harness.target) != original)
        #expect(try harness.savedBackups() == [original])
    }
}

@Test @MainActor func failedOverrideInstallKeepsBackupWhenTheTargetIsGone() throws {
    try withOverrideTestDirectory { directory in
        let harness = InstallerHarness(directory: directory)
        let cli = OverrideCLI(installer: harness.installer)
        let original = try originalOverride()
        try harness.writeOverride(original)
        harness.afterCommand = { [target = harness.target] in
            try FileManager.default.removeItem(at: target)
            throw CopyCancelled()
        }

        #expect(throws: CopyCancelled.self) {
            try cli.run("install", "main", "--min", "2560", "--max", "2560", "--yes")
        }
        #expect(!FileManager.default.fileExists(atPath: harness.target.path))
        #expect(try harness.savedBackups() == [original])

        harness.afterCommand = nil
        try cli.run("undo", "main", "--yes")
        #expect(try Data(contentsOf: harness.target) == original)
    }
}

@Test @MainActor func failedOverrideUndoKeepsTheHistoryAvailableForRetry() throws {
    try withOverrideTestDirectory { directory in
        let harness = InstallerHarness(directory: directory)
        let cli = OverrideCLI(installer: harness.installer)
        let original = try originalOverride()
        try harness.writeOverride(original)
        try cli.run("install", "main", "--min", "2560", "--max", "2560", "--yes")
        let installed = try Data(contentsOf: harness.target)

        harness.failCopy = true
        #expect(throws: CopyCancelled.self) { try cli.run("undo", "main", "--yes") }
        #expect(try Data(contentsOf: harness.target) == installed)
        #expect(try harness.savedBackups() == [original])
        #expect(try harness.consumedBackups().isEmpty)

        let undone = harness.backups.appending(path: "undone")
        let archives = try FileManager.default.contentsOfDirectory(atPath: undone.path)
        #expect(archives.isEmpty)

        harness.failCopy = false
        try cli.run("undo", "main", "--yes")
        #expect(try Data(contentsOf: harness.target) == original)
        #expect(try harness.savedBackups().isEmpty)
        #expect(try harness.consumedBackups() == [original])
    }
}

@Test @MainActor func overrideUndoRechecksTheCurrentBytesAfterApproval() throws {
    try withOverrideTestDirectory { directory in
        let harness = InstallerHarness(directory: directory)
        let cli = OverrideCLI(installer: harness.installer)
        let original = try originalOverride()
        try harness.writeOverride(original)
        try cli.run("install", "main", "--min", "2560", "--max", "2560", "--yes")

        let changed = Data("changed during approval".utf8)
        harness.beforeCommand = { [target = harness.target] in try changed.write(to: target) }
        #expect(throws: OverrideScriptFailure(status: 1, message: "The override changed while waiting for approval. Try again.")) {
            try cli.run("undo", "main", "--yes")
        }
        #expect(try Data(contentsOf: harness.target) == changed)
        #expect(try harness.savedBackups() == [original])
        #expect(try harness.consumedBackups().isEmpty)
        #expect(try harness.stagedFiles().isEmpty)
    }
}

@Test(arguments: [false, true])
@MainActor func overrideUndoRejectsInvalidOrMismatchedBackups(mismatched: Bool) throws {
    try withOverrideTestDirectory { directory in
        let harness = InstallerHarness(directory: directory)
        let current = try originalOverride()
        try harness.writeOverride(current)
        let wrongDisplay = DisplayOverride(vendor: vendor, product: product + 1, entries: [])
        let previous = mismatched ? try wrongDisplay.propertyListData() : Data("invalid plist".utf8)
        let backup = try harness.writeBackup(previous)

        // The temporary directory may be reported with or without its /private prefix.
        #expect {
            try harness.installer.undo(vendor: vendor, product: product)
        } throws: { error in
            switch error {
            case let OverrideFormatError.displayIDMismatch(url):
                mismatched && url.resolvingSymlinksInPath() == backup.resolvingSymlinksInPath()
            case let OverrideHistoryError.invalidBackup(url):
                !mismatched && url.resolvingSymlinksInPath() == backup.resolvingSymlinksInPath()
            default:
                false
            }
        }
        #expect(try Data(contentsOf: harness.target) == current)
        #expect(try harness.savedBackups() == [previous])
        #expect(!FileManager.default.fileExists(atPath: harness.backups.appending(path: "undone").path))
        #expect(harness.commands.isEmpty)
    }
}

@Test @MainActor func overrideInstallAndUndoRejectOversizedPlistsBeforePrompting() throws {
    try withOverrideTestDirectory { directory in
        let harness = InstallerHarness(directory: directory)
        let oversized = try originalOverride(metadata: Data(repeating: 0xab, count: 128 * 1024))
        try harness.writeOverride(oversized)
        let plan = DisplayOverride(vendor: vendor, product: product, entries: [OverrideEntry(width: 2560, height: 720)])
        let expectedError = OverrideFormatError.propertyListTooLarge(maximumBytes: 128 * 1024)

        #expect(throws: expectedError) { try harness.installer.install(plan) }
        #expect(try harness.activeBackups().isEmpty)

        let current = try originalOverride()
        try harness.writeOverride(current)
        _ = try harness.writeBackup(oversized)
        #expect(throws: expectedError) { try harness.installer.undo(vendor: vendor, product: product) }
        #expect(try Data(contentsOf: harness.target) == current)
        #expect(try harness.savedBackups() == [oversized])
        #expect(!FileManager.default.fileExists(atPath: harness.backups.appending(path: "undone").path))
        #expect(harness.commands.isEmpty)
    }
}

@Test func overrideShellQuotingPreservesSpacesAndQuotes() throws {
    let path = "/folder with spaces/User's \"display\" $(printf changed).plist"
    let process = Process()
    process.executableURL = URL(filePath: "/bin/sh")
    process.arguments = ["-c", "printf '%s' \(shellQuote(path))"]
    let pipe = Pipe()
    process.standardOutput = pipe
    try process.run()
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    #expect(process.terminationStatus == 0)
    #expect(String(decoding: output, as: UTF8.self) == path)
}

@Test func undoBackupReadsOnlyTheNewestMatchingEntry() throws {
    try withOverrideTestDirectory { directory in
        let harness = InstallerHarness(directory: directory)
        let installer = harness.installer
        #expect(try installer.undoBackup(vendor: vendor, product: product) == nil)
        #expect(!FileManager.default.fileExists(atPath: harness.backups.path))

        let original = try originalOverride()
        _ = try harness.writeBackup(original)
        let restored = try DisplayOverride(propertyList: original)
        #expect(try installer.undoBackup(vendor: vendor, product: product)?.displayOverride == restored)

        let newest = harness.backups.appending(path: "4c2d-773c-2.absent")
        try Data().write(to: newest)
        try Data().write(to: harness.backups.appending(path: "4c2d-773d-3.plist"))
        let absent = try #require(try installer.undoBackup(vendor: vendor, product: product))
        #expect(absent.displayOverride == nil)

        let invalid = harness.backups.appending(path: "4c2d-773c-3.plist")
        try Data().write(to: invalid)
        do {
            _ = try installer.undoBackup(vendor: vendor, product: product)
            Issue.record("Expected an invalid backup error")
        } catch let OverrideHistoryError.invalidBackup(url) {
            // The directory listing returns /private/var for the temporary directory's /var.
            #expect(url.resolvingSymlinksInPath() == invalid.resolvingSymlinksInPath())
        }
        #expect(harness.commands.isEmpty)
    }
}

private func originalOverride(metadata: Data = Data([0xab])) throws -> Data {
    try PropertyListSerialization.data(fromPropertyList: [
        "DisplayVendorID": vendor,
        "DisplayProductID": product,
        "DisplayProductName": "Odyssey",
        "Metadata": ["Values": [true, Date(timeIntervalSince1970: 123), metadata]],
        "scale-resolutions": [OverrideEntry(width: 3200, height: 900).data],
    ], format: .binary, options: 0)
}

private func withOverrideTestDirectory(_ action: (URL) throws -> Void) throws {
    let temporaryDirectory = ProcessInfo.processInfo.environment["TMPDIR"]
        .map { URL(filePath: $0, directoryHint: .isDirectory) } ?? FileManager.default.temporaryDirectory
    let directory = temporaryDirectory.appending(path: "User's \"override test\" \(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    try action(directory)
}

private final class InstallerHarness {
    let directory: URL
    let overrides: URL
    let backups: URL
    let target: URL
    var commands: [String] = []
    var backupsAtCopy: [[Data]] = []
    var redoAtMutation: [[Data]] = []
    var absentMarkersAtMutation: [Int] = []
    var failCopy = false
    var beforeCommand: (() throws -> Void)?
    var afterCommand: (() throws -> Void)?

    init(directory: URL) {
        self.directory = directory
        overrides = directory.appending(path: "System overrides")
        backups = directory.appending(path: "User backups")
        target = overridePath(vendor: vendor, product: product, in: overrides)
    }

    var installer: SystemOverrideInstaller {
        SystemOverrideInstaller(overrideDirectory: overrides, backupDirectory: backups) { command in
            self.commands.append(command)
            self.redoAtMutation.append(try self.archivedFiles().filter { $0.lastPathComponent == "redo.plist" }
                .map { try Data(contentsOf: $0) })
            self.absentMarkersAtMutation.append(try self.activeBackups().filter { $0.pathExtension == "absent" }.count)
            if command.contains("/usr/bin/install ") {
                self.backupsAtCopy.append(try self.savedBackups())
                if self.failCopy { throw CopyCancelled() }
            }
            try self.beforeCommand?()
            try self.runShell(command)
            try self.afterCommand?()
        }
    }

    private func runShell(_ command: String) throws {
        let temporaryTemplate = shellQuote(directory.appending(path: "aqp-display-XXXXXX").path)
        let script = command.replacingOccurrences(of: "/tmp/aqp-display-XXXXXX", with: temporaryTemplate)
            .replacingOccurrences(of: "/usr/bin/install -o root -g wheel -m 0644", with: "/usr/bin/install -m 0644")
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-c", script]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let message = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw OverrideScriptFailure(status: process.terminationStatus, message: message)
        }
    }

    func stagedFiles() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("aqp-display-") }
    }

    func activeBackups() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil)
            .filter { ["plist", "absent"].contains($0.pathExtension) && $0.lastPathComponent.hasPrefix("4c2d-773c-") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func savedBackups() throws -> [Data] {
        try activeBackups().filter { $0.pathExtension == "plist" }.map { try Data(contentsOf: $0) }
    }

    func consumedBackups() throws -> [Data] {
        try archivedFiles().filter { $0.pathExtension == "plist" && $0.lastPathComponent.hasPrefix("4c2d-773c-") }
            .map { try Data(contentsOf: $0) }
    }

    func archivedFiles() throws -> [URL] {
        let undone = backups.appending(path: "undone", directoryHint: .isDirectory)
        guard FileManager.default.fileExists(atPath: undone.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: undone, includingPropertiesForKeys: nil).flatMap {
            try FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)
        }
    }

    func writeOverride(_ data: Data) throws {
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: target)
    }

    func writeBackup(_ data: Data) throws -> URL {
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
        let backup = backups.appending(path: "4c2d-773c-1.plist")
        try data.write(to: backup)
        return backup
    }
}

private struct CopyCancelled: Error {}

private struct OverrideScriptFailure: Error, Equatable {
    let status: Int32
    let message: String
}
