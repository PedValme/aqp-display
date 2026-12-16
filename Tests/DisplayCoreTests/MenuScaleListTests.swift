@testable import AQPDisplayMenu
@testable import DisplayCore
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

    init(failure: OverrideInstallationError? = nil) {
        self.failure = failure
    }

    var calls: [Call] { recorded.withLock { $0 } }

    func install(_ displayOverride: DisplayOverride) throws {
        #expect(!Thread.isMainThread)
        let data = try displayOverride.propertyListData()
        recorded.withLock { $0.append(.install(data)) }
        if let failure { throw failure }
    }

    func undo(vendor: UInt32, product: UInt32) {
        #expect(!Thread.isMainThread)
        recorded.withLock { $0.append(.undo(vendor, product)) }
    }
}

private struct MenuTestDisplays: DisplayProvider {
    let display: DisplayInfo

    @MainActor
    func displays() -> [DisplayInfo] { [display] }
}

@MainActor
private final class MenuScaleListFixture {
    let display: DisplayInfo
    let installer: MenuTestInstaller
    var installed: DisplayOverride?
    var native: (width: UInt32, height: UInt32)? = (3840, 2160)
    var backup: OverrideBackup?

    lazy var model = MenuModel(
        loginItemService: nil,
        provider: MenuTestDisplays(display: display),
        scaleListServices: ScaleListServices(
            makeInstaller: { [installer] in installer },
            loadInstalled: { [unowned self] _, _ in installed },
            nativePixelSize: { [unowned self] _ in native },
            loadBackup: { [unowned self] _, _ in backup }
        )
    )

    init(builtIn: Bool = false, failure: OverrideInstallationError? = nil) {
        display = DisplayInfo(id: 42, name: "Test Monitor", vendor: 5, product: 7, serial: 1,
                              isMain: true, isBuiltin: builtIn, currentMode: nil, modes: [])
        installer = MenuTestInstaller(failure: failure)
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
        guard case let .confirming(_, change) = model.scaleListState else {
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
        #expect(fixture.options?.install?.diff?.added == expected.entries.sorted())
        #expect(fixture.options?.install?.diff?.removed.isEmpty == true)

        fixture.installed = fixture.makeOverride(expected.entries.reversed())
        fixture.model.refreshScaleListOptions()
        #expect(fixture.options?.install == nil)

        let removed = OverrideEntry(width: 100, height: 100)
        fixture.installed = fixture.makeOverride([expected.entries[0], removed])
        let change = try fixture.request(.install)
        #expect(change.diff?.added.count == expected.entries.count - 1)
        #expect(change.diff?.removed == [removed])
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
        guard case let .confirming(_, updated) = fixture.model.scaleListState else {
            Issue.record("Expected an updated install confirmation")
            return
        }
        #expect(updated.diff?.removed.count == 1)
        #expect(fixture.installer.calls.isEmpty)

        fixture.native = (1920, 1080)
        await fixture.model.confirmScaleListChange(updated, for: fixture.display)
        guard case let .confirming(_, replanned) = fixture.model.scaleListState else {
            Issue.record("Expected a confirmation for the new native size")
            return
        }
        #expect(replanned != updated)
        #expect(fixture.installer.calls.isEmpty)

        await fixture.model.confirmScaleListChange(replanned, for: fixture.display)
        #expect(fixture.installer.calls.count == 1)
    }

    @Test func cancelledAdministratorPromptReturnsQuietly() async throws {
        let fixture = MenuScaleListFixture(failure: OverrideInstallationError(
            status: 1, message: "execution error: User canceled. (-128)"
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
        #expect(change.diff?.added.isEmpty == true)
        #expect(change.diff?.removed.count == installed.entries.count)

        await fixture.model.confirmScaleListChange(change, for: fixture.display)
        #expect(fixture.installer.calls == [.undo(fixture.display.vendor, fixture.display.product)])
        guard case let .result(message, _, isError) = fixture.model.scaleListState else {
            Issue.record("Expected an undo result")
            return
        }
        #expect(!isError)
        #expect(message.contains("Unplug and replug"))
    }
}
