@testable import AQPDisplayMenu
@testable import DisplayCore
import Dispatch
import Foundation
import os
import Testing

private final class MenuTestInstaller: OverrideInstaller, Sendable {
    enum Call: Equatable, Sendable {
        case install(Data)
        case undo(UInt32, UInt32)
    }

    private let recorded = OSAllocatedUnfairLock(initialState: [Call]())
    private let failure: OverrideInstallationError?
    private let onInstall: (@Sendable () -> Void)?

    init(failure: OverrideInstallationError? = nil, onInstall: (@Sendable () -> Void)? = nil) {
        self.failure = failure
        self.onInstall = onInstall
    }

    var calls: [Call] { recorded.withLock { $0 } }

    func install(_ displayOverride: DisplayOverride) throws {
        #expect(!Thread.isMainThread)
        let data = try displayOverride.propertyListData()
        let isFirstCall = recorded.withLock {
            $0.append(.install(data))
            return $0.count == 1
        }
        if isFirstCall { onInstall?() }
        if let failure { throw failure }
    }

    func undo(vendor: UInt32, product: UInt32) throws {
        #expect(!Thread.isMainThread)
        recorded.withLock { $0.append(.undo(vendor, product)) }
        if let failure { throw failure }
    }
}

@MainActor
private final class MenuTestDisplays: DisplayProvider {
    var connected: [DisplayInfo]

    init(_ connected: [DisplayInfo]) { self.connected = connected }

    func displays() -> [DisplayInfo] { connected }
}

@MainActor
private final class MenuScaleListFixture {
    let display: DisplayInfo
    let installer: MenuTestInstaller
    let provider: MenuTestDisplays
    var installed: DisplayOverride?
    var installedError: (any Error)?
    var native: (width: UInt32, height: UInt32)? = (3840, 2160)
    var backup: OverrideBackup?

    lazy var model = MenuModel(
        loginItemService: nil,
        provider: provider,
        scaleListServices: ScaleListServices(
            makeInstaller: { [installer] in installer },
            loadInstalled: { [unowned self] _, _ in
                if let installedError { throw installedError }
                return installed
            },
            nativePixelSize: { [unowned self] _ in native },
            loadBackup: { [unowned self] _, _ in backup }
        )
    )

    init(builtIn: Bool = false, failure: OverrideInstallationError? = nil, onInstall: (@Sendable () -> Void)? = nil) {
        display = DisplayInfo(id: 42, name: "Test Monitor", vendor: 5, product: 7, serial: 1,
                              isMain: true, isBuiltin: builtIn, currentMode: nil, modes: [])
        installer = MenuTestInstaller(failure: failure, onInstall: onInstall)
        provider = MenuTestDisplays([display])
    }

    var options: ScaleListOptions? { model.scaleListOptions[display.id] }

    func makeOverride(_ entries: [OverrideEntry]) -> DisplayOverride {
        DisplayOverride(vendor: display.vendor, product: display.product, entries: entries)
    }

    func defaultOverride() throws -> DisplayOverride {
        makeOverride(try OverridePlan(nativeWidth: 3840, nativeHeight: 2160).entries)
    }

    func request(_ action: ScaleListAction) throws -> ScaleListChange {
        model.refresh()
        model.requestScaleListChange(action, for: display)
        guard case let .confirming(_, change, _) = model.scaleListState else {
            throw FixtureError.missingConfirmation
        }
        return change
    }

    enum FixtureError: Error { case missingConfirmation }
}

@MainActor
struct MenuScaleListTests {
    @Test func offersInstallForMissingOrDifferentOverride() throws {
        let fixture = MenuScaleListFixture()
        let expected = try fixture.defaultOverride()
        fixture.model.refresh()
        #expect(fixture.options?.install?.diff.added == expected.entries.sorted())
        #expect(fixture.options?.install?.diff.removed.isEmpty == true)
        #expect(fixture.options?.install?.title == "Add More Scales…")
        #expect(fixture.options?.install?.confirmationLines == ["Up to 121 sizes will be added."])

        fixture.installed = fixture.makeOverride(expected.entries.reversed())
        fixture.model.refreshScaleListOptions()
        #expect(fixture.options?.install == nil)

        let removed = OverrideEntry(width: 100, height: 100)
        fixture.installed = fixture.makeOverride([expected.entries[0], removed])
        let change = try fixture.request(.install)
        #expect(change.diff.added.count == expected.entries.count - 1)
        #expect(change.diff.removed == [removed])
        #expect(change.title == "Replace Scale List…")
        #expect(change.confirmationLines == [
            "This replaces the current scale list. Another app may have created it. You can undo this change.",
            "Up to 120 sizes will be added.",
            "1 size will be removed.",
        ])
    }

    @Test func builtInAndUnavailableNativeSizeHaveNoInstall() {
        let builtIn = MenuScaleListFixture(builtIn: true)
        builtIn.model.refresh()
        #expect(builtIn.options == nil)

        let external = MenuScaleListFixture()
        external.native = nil
        external.model.refresh()
        #expect(external.options?.install == nil)
        #expect(external.options?.installReason == "Native pixel size unavailable.")

        external.native = (UInt32.max, 2160)
        external.model.refreshScaleListOptions()
        #expect(external.options?.install == nil)
        #expect(external.options?.installReason == "Native size exceeds the scale list limits.")
    }

    @Test func confirmInstallsOnceAndShowsDismissibleReconnectMessage() async throws {
        let fixture = MenuScaleListFixture()
        let original = try PropertyListSerialization.data(fromPropertyList: [
            "DisplayVendorID": fixture.display.vendor,
            "DisplayProductID": fixture.display.product,
            "DisplayProductName": "Test Monitor",
            "scale-resolutions": [OverrideEntry(width: 1920, height: 1080).data],
        ], format: .binary, options: 0)
        let installed = try DisplayOverride(propertyList: original)
        fixture.installed = installed
        let expected = try installed.replacingEntries(with: fixture.defaultOverride().entries)
        let change = try fixture.request(.install)
        #expect(fixture.installer.calls.isEmpty)

        await fixture.model.confirmScaleListChange(change, for: fixture.display)
        await fixture.model.confirmScaleListChange(change, for: fixture.display)
        let calls = fixture.installer.calls
        #expect(calls.count == 1)
        guard case let .install(data) = calls.first else {
            Issue.record("Expected an install call")
            return
        }
        #expect(try DisplayOverride(propertyList: data) == expected)
        guard case let .result(message, displayName, isError) = fixture.model.scaleListState else {
            Issue.record("Expected an install result")
            return
        }
        #expect(!isError)
        #expect(displayName == fixture.display.name)
        #expect(message.contains("Unplug and replug"))
        fixture.model.dismissScaleListResult()
        #expect(fixture.model.scaleListState == nil)
    }

    @Test func changedPlanOrInstalledListRequiresAnotherConfirmation() async throws {
        let fixture = MenuScaleListFixture()
        let original = try fixture.request(.install)
        fixture.installed = fixture.makeOverride([OverrideEntry(width: 1, height: 1)])
        await fixture.model.confirmScaleListChange(original, for: fixture.display)
        guard case let .confirming(_, updated, notice) = fixture.model.scaleListState else {
            Issue.record("Expected an updated install confirmation")
            return
        }
        #expect(updated.diff.removed.count == 1)
        #expect(notice == "The scale list changed. Review it again.")
        #expect(fixture.installer.calls.isEmpty)

        fixture.native = (1920, 1080)
        await fixture.model.confirmScaleListChange(updated, for: fixture.display)
        guard case let .confirming(_, replanned, planNotice) = fixture.model.scaleListState else {
            Issue.record("Expected a confirmation for the new native size")
            return
        }
        #expect(replanned != updated)
        #expect(planNotice == notice)
        #expect(fixture.installer.calls.isEmpty)

        await fixture.model.confirmScaleListChange(replanned, for: fixture.display)
        #expect(fixture.installer.calls.count == 1)
    }

    @Test func cancelledAdministratorPromptReturnsQuietly() async throws {
        let fixture = MenuScaleListFixture(failure: OverrideInstallationError(
            status: 1, message: "0:117: execution error: User canceled. (-128)"
        ))
        let change = try fixture.request(.install)
        await fixture.model.confirmScaleListChange(change, for: fixture.display)
        #expect(fixture.installer.calls.count == 1)
        #expect(fixture.model.scaleListState == nil)
        #expect(fixture.options?.install != nil)
    }

    @Test func installerFailureShowsItsMessage() async throws {
        let message = "The override changed while waiting for approval."
        let fixture = MenuScaleListFixture(failure: OverrideInstallationError(status: 1, message: message))
        let change = try fixture.request(.install)
        await fixture.model.confirmScaleListChange(change, for: fixture.display)
        guard case let .result(result, _, isError) = fixture.model.scaleListState else {
            Issue.record("Expected an error result")
            return
        }
        #expect(result == message)
        #expect(isError)

        fixture.model.requestScaleListChange(.install, for: fixture.display)
        guard case .confirming = fixture.model.scaleListState else {
            Issue.record("Expected the new confirmation to replace the result")
            return
        }
    }

    @Test func undoRequiresHistoryAndReportsSuccess() async throws {
        let fixture = MenuScaleListFixture()
        fixture.model.refresh()
        #expect(fixture.options?.undo == nil)
        fixture.model.requestScaleListChange(.undo, for: fixture.display)
        #expect(fixture.model.scaleListState == nil)

        let installed = try fixture.defaultOverride()
        fixture.installed = installed
        fixture.native = nil
        fixture.backup = OverrideBackup(displayOverride: nil, url: URL(filePath: "/unused.absent"), data: nil)
        let change = try fixture.request(.undo)
        #expect(change.diff.added.isEmpty == true)
        #expect(change.diff.removed.count == installed.entries.count)
        #expect(change.confirmationLines.first == "The added scale list will be removed.")

        await fixture.model.confirmScaleListChange(change, for: fixture.display)
        #expect(fixture.installer.calls == [.undo(fixture.display.vendor, fixture.display.product)])
        guard case let .result(message, _, isError) = fixture.model.scaleListState else {
            Issue.record("Expected an undo result")
            return
        }
        #expect(!isError)
        #expect(message.contains("Unplug and replug"))
    }

    @Test func workingRefusesRequestsAndKeepsOptionsUntilInstallerReturns() async throws {
        let (started, signal) = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        let fixture = MenuScaleListFixture {
            signal.yield(())
            signal.finish()
            release.wait()
        }
        let display = fixture.display
        fixture.provider.connected.append(DisplayInfo(
            id: 43, name: "Second Test Monitor", vendor: display.vendor, product: display.product, serial: 2,
            isMain: false, isBuiltin: false, currentMode: nil, modes: []
        ))
        let change = try fixture.request(.install)
        let installed = try fixture.defaultOverride()
        let operation = Task {
            defer { signal.finish() }
            await fixture.model.confirmScaleListChange(change, for: display)
        }
        for await _ in started {
            if case let .working(displayName) = fixture.model.scaleListState {
                #expect(displayName == display.name)
            } else {
                Issue.record("Expected the installer to be working")
            }
            #expect(fixture.model.isChangingScaleList)
            fixture.installed = installed
            fixture.model.refresh()
            #expect(fixture.options?.install == change)
            fixture.model.requestScaleListChange(.install, for: display)
            #expect(fixture.model.isChangingScaleList)
            await fixture.model.confirmScaleListChange(change, for: display)
            #expect(fixture.installer.calls.count == 1)
            release.signal()
        }
        await operation.value
        #expect(!fixture.model.isChangingScaleList)
        #expect(fixture.options?.install == nil)
        guard case let .result(message, _, isError) = fixture.model.scaleListState else {
            Issue.record("Expected a result after the installer was released")
            return
        }
        #expect(!isError)
        #expect(message.contains("each monitor of this model"))
    }

    @Test func changedUndoBackupRequiresAnotherConfirmation() async throws {
        let fixture = MenuScaleListFixture()
        fixture.installed = try fixture.defaultOverride()
        let previous = fixture.makeOverride([OverrideEntry(width: 100, height: 100)])
        let data = try previous.propertyListData()
        fixture.backup = OverrideBackup(displayOverride: previous, url: URL(filePath: "/old.plist"), data: data)
        let change = try fixture.request(.undo)
        #expect(change.title == "Undo Scale List Change…")
        #expect(change.confirmationLines.first == "The previous scale list will be restored.")
        #expect(!change.confirmationLines.contains("Any changes made since then will be replaced."))

        fixture.backup = OverrideBackup(displayOverride: previous, url: URL(filePath: "/new.plist"), data: data)
        await fixture.model.confirmScaleListChange(change, for: fixture.display)
        guard case let .confirming(_, updated, notice) = fixture.model.scaleListState else {
            Issue.record("Expected a new undo confirmation")
            return
        }
        #expect(updated != change)
        #expect(notice == "The scale list changed. Review it again.")
        #expect(fixture.installer.calls.isEmpty)
        await fixture.model.confirmScaleListChange(updated, for: fixture.display)
        #expect(fixture.installer.calls == [.undo(fixture.display.vendor, fixture.display.product)])
    }

    @Test func disconnectedDisplayCannotConfirm() async throws {
        let fixture = MenuScaleListFixture()
        let change = try fixture.request(.install)
        fixture.provider.connected = []
        await fixture.model.confirmScaleListChange(change, for: fixture.display)
        #expect(fixture.installer.calls.isEmpty)
        guard case let .result(message, _, isError) = fixture.model.scaleListState else {
            Issue.record("Expected a disconnected display error")
            return
        }
        #expect(isError)
        #expect(message == "Test Monitor is no longer connected.")
    }

    @Test func undoFailureShowsCleanMessageAndKeepsUndoAvailable() async throws {
        let raw = "0:117: execution error: Could not restore the previous scale list. (1)"
        let error = OverrideInstallationError(status: 1, message: raw)
        #expect(error.localizedDescription == raw)
        let fixture = MenuScaleListFixture(failure: error)
        fixture.installed = fixture.makeOverride([OverrideEntry(width: 300, height: 200)])
        fixture.backup = OverrideBackup(displayOverride: nil, url: URL(filePath: "/unused.absent"), data: nil)
        let change = try fixture.request(.undo)
        #expect(change.confirmationLines.contains("Any changes made since then will be replaced."))
        await fixture.model.confirmScaleListChange(change, for: fixture.display)
        #expect(fixture.options?.undo == change)
        guard case let .result(message, _, isError) = fixture.model.scaleListState else {
            Issue.record("Expected an undo error")
            return
        }
        #expect(isError)
        #expect(message == "Could not restore the previous scale list.")
    }

    @Test func unreadableInstalledListBlocksInstallAndUndo() {
        let fixture = MenuScaleListFixture()
        fixture.installedError = OverrideFormatError.invalidHiDPIFlags
        fixture.native = nil
        fixture.backup = OverrideBackup(displayOverride: nil, url: URL(filePath: "/unused.absent"), data: nil)
        fixture.model.refresh()
        #expect(fixture.options?.install == nil)
        #expect(fixture.options?.undo == nil)
        #expect(fixture.options?.blockedReason ==
            "This monitor already has a scale list that AQP Display can’t read, so it won’t change it.")
    }

    @Test func variantOnlyChangesReplaceEntriesWithoutCountingSizes() {
        let fixture = MenuScaleListFixture()
        let current = fixture.makeOverride([OverrideEntry(width: 3840, height: 2160)])
        let proposed = fixture.makeOverride([OverrideEntry(width: 3840, height: 2160, isHiDPI: true)])
        let change = ScaleListChange(target: .install(proposed), installed: current)
        #expect(change.title == "Replace Scale List…")
        #expect(change.confirmationLines.count == 2)
        #expect(change.confirmationLines.last == "The scale list will be updated.")
    }
}
