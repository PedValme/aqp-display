@testable import AQPDisplayMenu
@testable import DisplayCore
import Foundation
import os
import Testing

@Suite(.serialized)
@MainActor
struct BrightnessTests {
    @Test func convertsPercentWithMonitorMaximum() throws {
        let reading = try #require(BrightnessReading(current: 128, maximum: 255))
        #expect(reading.percent.rounded() == 50)
        #expect(reading.rawValue(for: 50) == 128)
        #expect(reading.rawValue(for: 30) == 77)
        #expect(reading.rawValue(for: 100) == 255)
        #expect(BrightnessReading(current: 0, maximum: 0) == nil)
    }

    @Test func distinguishesTransportFailureFromAnUnusableReply() {
        let transport = DDCBrightness.readReply { throw CocoaError(.fileReadUnknown) }
        let wrongCode = DDCBrightness.readReply { throw DDCReplyError.unexpectedCode(expected: 0x10, actual: 0x60) }
        let unsupported = DDCBrightness.readReply { throw DDCReplyError.unsupportedFeature(0x10) }
        let zeroMax = DDCBrightness.readReply { (0, 0) }

        #expect(transport == .failure(.noControl))
        #expect(wrongCode == .failure(.noReport))
        #expect(unsupported == .failure(.noReport))
        #expect(zeroMax == .failure(.noReport))
        #expect(BrightnessReadFailure.noControl.message == "This monitor doesn't accept brightness control.")
        #expect(BrightnessReadFailure.noReport.message == "This monitor doesn't report its brightness.")
    }

    @Test func builtInDisplayHasNoBrightnessControl() {
        let display = DisplayInfo(id: 1, name: "Built-in", vendor: 1, product: 1, serial: 1, isMain: true,
                                  isBuiltin: true, currentMode: nil, modes: [])
        let fixture = Fixture(display: display)
        #expect(fixture.control() == nil)
    }

    @Test func throttlesDragAndWritesReleaseLast() async throws {
        let fixture = Fixture()
        let time = ManualBrightnessDelay()
        let control = try #require(fixture.control(wait: time.wait))
        var intervals = time.intervals.makeAsyncIterator()
        control.requestRead(.menuOpened)
        await control.waitForIdle()

        control.setEditing(true)
        control.setPercent(20)
        #expect(await intervals.next() == .milliseconds(100))
        #expect(fixture.device.writes == [51])
        #expect(try fixture.preferences.savedPercent(for: fixture.display) == nil)

        control.setPercent(30)
        control.setPercent(40)
        control.setPercent(60)
        control.setEditing(false)
        #expect(fixture.device.writes == [51])
        await time.advance()
        #expect(await intervals.next() == .milliseconds(100))
        #expect(fixture.device.writes == [51, 153])
        #expect(try fixture.preferences.savedPercent(for: fixture.display) == 60)
        await time.advance()
        await control.waitForIdle()
    }

    @Test func failedWriteLeavesSavedValueAndNextSuccessfulStepClearsError() async throws {
        let fixture = Fixture()
        let control = try #require(fixture.control())
        try fixture.preferences.save(25, for: fixture.display)
        control.requestRead(.displayChange)
        await control.waitForIdle()

        fixture.device.setFailingWrites(true)
        control.setPercent(44)
        await control.waitForIdle()
        #expect(control.error == "Could not change brightness.")
        #expect(try fixture.preferences.savedPercent(for: fixture.display) == 25)

        fixture.device.setFailingWrites(false)
        control.setPercent(45)
        await control.waitForIdle()
        #expect(control.error == nil)
        #expect(fixture.device.writes == [115])
        #expect(try fixture.preferences.savedPercent(for: fixture.display) == 45)
    }

    @Test func readStartedBeforeDragCannotReplaceItsValueOrSaveAnOlderValue() async throws {
        let fixture = Fixture()
        let control = try #require(fixture.control())
        try fixture.preferences.save(20, for: fixture.display)
        control.requestRead(.displayChange)
        await control.waitForIdle()

        let started = AsyncStream<Void>.makeStream()
        let gate = DispatchSemaphore(value: 0)
        fixture.device.beforeNextRead {
            started.continuation.yield(())
            gate.wait()
        }
        control.requestRead(.menuOpened)
        var readings = started.stream.makeAsyncIterator()
        _ = await readings.next()
        control.setEditing(true)
        control.setPercent(70)
        gate.signal()
        await control.waitForIdle()
        #expect(control.value == .available(percent: 70))
        #expect(try fixture.preferences.savedPercent(for: fixture.display) == 20)

        control.setEditing(false)
        await control.waitForIdle()
        #expect(try fixture.preferences.savedPercent(for: fixture.display) == 70)
    }

    @Test func openingMenuAdoptsMonitorChangeOnlyForAnExistingEntry() async throws {
        let fixture = Fixture()
        let control = try #require(fixture.control())
        fixture.device.setReading(current: 3, maximum: 8)
        control.requestRead(.menuOpened)
        await control.waitForIdle()
        #expect(control.value == .available(percent: 37.5))
        #expect(!FileManager.default.fileExists(atPath: fixture.url.path))

        try fixture.preferences.save(70, for: fixture.display)
        control.requestRead(.displayChange)
        await control.waitForIdle()
        #expect(try fixture.preferences.savedPercent(for: fixture.display) == 70)
        control.requestRead(.menuOpened)
        await control.waitForIdle()
        #expect(try fixture.preferences.savedPercent(for: fixture.display) == 37.5)
        #expect(fixture.device.writes.isEmpty)
    }

    @Test func restoringWritesOnlyADifferingSavedValue() async throws {
        let fixture = Fixture()
        let control = try #require(fixture.control())
        fixture.device.setReading(current: 4, maximum: 8)
        control.requestRead(.restore)
        await control.waitForIdle()
        #expect(fixture.device.writes.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.url.path))

        try fixture.preferences.save(50, for: fixture.display)
        control.requestRead(.restore)
        await control.waitForIdle()
        #expect(fixture.device.writes.isEmpty)

        fixture.device.setReading(current: 2, maximum: 8)
        control.requestRead(.restore)
        await control.waitForIdle()
        #expect(fixture.device.writes == [4])
        #expect(control.value == .available(percent: 50))
        #expect(try fixture.preferences.savedPercent(for: fixture.display) == 50)
    }

    @Test func launchWakeAndReconnectRestoreButAModeChangeDoesNot() async throws {
        let fixture = Fixture()
        let device = fixture.device
        // The checks after each restore run to their end here, so none of them explains the next step.
        let menu = BrightnessMenuModel(makeControl: { fixture.control(for: $0, wait: Fixture.noWait) })
        try fixture.preferences.save(60, for: fixture.display)

        func settle(_ displays: [DisplayInfo], monitorAt current: UInt16 = 71) async {
            device.setReading(current: current, maximum: 100)
            menu.displaysChanged(displays)
            await menu.row(for: fixture.display)?.control.waitForIdle(includingRestoreChecks: true)
        }

        await settle([fixture.display])
        #expect(device.writes == [60], "launch")
        await settle([fixture.display])
        #expect(device.writes == [60], "mode change")
        menu.willSleep()
        await settle([fixture.display])
        #expect(device.writes == [60], "asleep")
        menu.didWake()
        await settle([fixture.display])
        #expect(device.writes == [60, 60], "wake")
        menu.displayRemoved(fixture.display.id)
        await settle([fixture.display])
        #expect(device.writes == [60, 60, 60], "replug within one settle")
        // A closed laptop: its only display leaves, the Mac sleeps, and the display returns with the wake.
        menu.displayRemoved(fixture.display.id)
        menu.willSleep()
        menu.didWake()
        await settle([])
        await settle([fixture.display])
        #expect(device.writes == [60, 60, 60, 60], "replug across a sleep")
        #expect(try fixture.preferences.savedPercent(for: fixture.display) == 60)
    }

    // The monitor loads its preset after the slider moved within the checks.
    @Test(arguments: [false, true])
    func aSliderMoveDuringTheChecksIsKeptToo(drags: Bool) async throws {
        let fixture = Fixture()
        let device = fixture.device
        let time = ManualBrightnessChecks()
        let control = try #require(fixture.control(wait: time.wait))
        try fixture.preferences.save(60, for: fixture.display)
        control.requestRead(.restore)
        await control.waitForIdle()
        #expect(device.writes == [153])

        if drags { control.setEditing(true) }
        control.setPercent(40)
        if drags { control.setEditing(false) }
        await control.waitForIdle()
        #expect(try fixture.preferences.savedPercent(for: fixture.display) == 40)
        device.setReading(current: 71, maximum: 100)
        time.finish()
        await control.waitForIdle(includingRestoreChecks: true)
        #expect(device.writes.last == 40)
        #expect(control.value == .available(percent: 40))
        #expect(try fixture.preferences.savedPercent(for: fixture.display) == 40)
    }

    @Test func aMonitorThatIgnoresTheRestoreDoesNotReplaceTheSavedValue() async throws {
        let fixture = Fixture()
        let device = fixture.device
        let control = try #require(fixture.control(wait: Fixture.noWait))
        try fixture.preferences.save(60, for: fixture.display)
        device.setIgnoringWrites(true)
        control.requestRead(.restore)
        await control.waitForIdle(includingRestoreChecks: true)
        control.requestRead(.menuOpened)
        await control.waitForIdle()
        #expect(try fixture.preferences.savedPercent(for: fixture.display) == 60)

        // The next restore starts afresh, and once it works the monitor's level is adopted again.
        device.setIgnoringWrites(false)
        control.requestRead(.restore)
        await control.waitForIdle(includingRestoreChecks: true)
        device.setReading(current: 30, maximum: 100)
        control.requestRead(.menuOpened)
        await control.waitForIdle()
        #expect(try fixture.preferences.savedPercent(for: fixture.display) == 30)
    }

    @Test func aMonitorWhoseSliderWasNeverUsedIsNotTouched() async throws {
        let fixture = Fixture()
        let menu = BrightnessMenuModel(makeControl: { fixture.control(for: $0) })
        menu.displaysChanged([fixture.display])
        await menu.row(for: fixture.display)?.control.waitForIdle()
        menu.suspend()
        menu.displaysChanged([fixture.display])
        _ = menu.menuOpened()
        await menu.row(for: fixture.display)?.control.waitForIdle()
        #expect(fixture.device.writes.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.url.path))
    }

    @Test(arguments: [false, true])
    func menuReadRestoresAfterReconnectFailure(readFails: Bool) async throws {
        let fixture = Fixture()
        let control = try #require(fixture.control(wait: Fixture.pauseRestoreChecks))
        defer { control.suspend() }
        try fixture.preferences.save(60, for: fixture.display)
        fixture.device.setFailingReads(readFails)
        fixture.device.setFailingWrites(!readFails)
        control.requestRead(.restore)
        await control.waitForIdle()
        #expect(fixture.device.writes.isEmpty)

        fixture.device.setFailingReads(false)
        fixture.device.setFailingWrites(false)
        control.requestRead(.menuOpened)
        await control.waitForIdle()
        #expect(fixture.device.writes == [153])
        #expect(try fixture.preferences.savedPercent(for: fixture.display) == 60)
        #expect(control.error == nil)
    }

    @Test(arguments: [false, true])
    func reconnectRetriesForAWhileThenLeavesTheMonitorAndTheSavedValueAlone(readsFail: Bool) async throws {
        let fixture = Fixture()
        let intervals = OSAllocatedUnfairLock(initialState: [Duration]())
        let wait: @Sendable (Duration) async -> Void = { duration in
            intervals.withLock { $0.append(duration) }
        }
        let control = try #require(fixture.control(wait: wait))
        try fixture.preferences.save(60, for: fixture.display)
        fixture.device.setFailingReads(readsFail)
        fixture.device.setFailingWrites(!readsFail)
        control.requestRead(.restore)
        await control.waitForIdle(includingRestoreChecks: true)
        #expect(intervals.withLock { $0.filter { $0 == .seconds(2) } }.count == 10)
        #expect(fixture.device.readCount == 11)

        // Hours later the monitor's own buttons rule, and the saved value waits for the next reconnect.
        fixture.device.setFailingReads(false)
        fixture.device.setFailingWrites(false)
        fixture.device.setReading(current: 25, maximum: 100)
        control.requestRead(.menuOpened)
        await control.waitForIdle()
        #expect(control.value == .available(percent: 25))
        #expect(fixture.device.writes.isEmpty)
        #expect(try fixture.preferences.savedPercent(for: fixture.display) == 60)

        control.requestRead(.restore)
        await control.waitForIdle(includingRestoreChecks: true)
        #expect(fixture.device.writes == [60])

        // With the restore done, a change made on the monitor is adopted again.
        fixture.device.setReading(current: 30, maximum: 100)
        control.requestRead(.menuOpened)
        await control.waitForIdle()
        #expect(try fixture.preferences.savedPercent(for: fixture.display) == 30)
    }

    @Test func aPresetTheMonitorLoadsAfterReconnectingIsReplacedButALaterChangeIsNot() async throws {
        let fixture = Fixture()
        let device = fixture.device
        let checks = OSAllocatedUnfairLock(initialState: 0)
        let presetAtThirdCheck: @Sendable (Duration) async -> Void = { duration in
            guard duration == .seconds(2) else { return }
            if checks.withLock({ $0 += 1; return $0 }) == 3 { device.setReading(current: 71, maximum: 100) }
        }
        device.setReading(current: 50, maximum: 100)
        let control = try #require(fixture.control(wait: presetAtThirdCheck))
        try fixture.preferences.save(90, for: fixture.display)
        control.requestRead(.restore)
        await control.waitForIdle(includingRestoreChecks: true)
        #expect(device.writes == [90, 90])
        #expect(control.value == .available(percent: 90))
        #expect(checks.withLock { $0 } == 10)

        device.setReading(current: 30, maximum: 100)
        control.requestRead(.menuOpened)
        await control.waitForIdle()
        #expect(device.writes == [90, 90])
        #expect(control.value == .available(percent: 30))
        #expect(try fixture.preferences.savedPercent(for: fixture.display) == 30)
    }

    @Test func aFailedRestoringWriteIsRetriedUntilItWorks() async throws {
        let fixture = Fixture()
        let device = fixture.device
        let recover: @Sendable (Duration) async -> Void = { duration in
            if duration == .seconds(2) { device.setFailingWrites(false) }
        }
        let control = try #require(fixture.control(wait: recover))
        try fixture.preferences.save(60, for: fixture.display)
        device.setFailingWrites(true)
        control.requestRead(.restore)
        await control.waitForIdle(includingRestoreChecks: true)
        #expect(device.writes == [153])
        #expect(control.error == nil)
    }

    @Test func suspendEndsARestoreAndKeepsTheSavedValue() async throws {
        let fixture = Fixture()
        let control = try #require(fixture.control(wait: Fixture.pauseRestoreChecks))
        try fixture.preferences.save(60, for: fixture.display)
        fixture.device.setFailingWrites(true)
        control.requestRead(.restore)
        await control.waitForIdle()

        control.suspend()
        fixture.device.setFailingWrites(false)
        control.resume()
        control.requestRead(.menuOpened)
        await control.waitForIdle()
        #expect(fixture.device.writes.isEmpty)
        #expect(try fixture.preferences.savedPercent(for: fixture.display) == 60)
    }

    @Test func aFailedSliderStepDuringTheChecksLeavesTheSavedLevelInCharge() async throws {
        let fixture = Fixture()
        let device = fixture.device
        let time = ManualBrightnessChecks()
        let control = try #require(fixture.control(wait: time.wait))
        try fixture.preferences.save(60, for: fixture.display)
        control.requestRead(.restore)
        await control.waitForIdle()

        device.setFailingWrites(true)
        control.setPercent(40)
        await control.waitForIdle()
        device.setFailingWrites(false)
        device.setReading(current: 71, maximum: 100)
        time.finish()
        await control.waitForIdle(includingRestoreChecks: true)
        #expect(device.writes == [153, 60])
        #expect(try fixture.preferences.savedPercent(for: fixture.display) == 60)
    }

    @Test func openingTheMenuAfterAMissedWakeFindsANewMonitor() async throws {
        let fixture = Fixture()
        let menu = BrightnessMenuModel(makeControl: { fixture.control(for: $0) })
        menu.displaysChanged([])
        menu.willSleep()
        menu.displaysChanged([fixture.display])
        #expect(menu.row(for: fixture.display) == nil)
        #expect(menu.menuOpened())
        menu.displaysChanged([fixture.display])
        #expect(menu.row(for: fixture.display) != nil)
    }

    @Test func aSliderStepReplacesTheLevelBeingRestored() async throws {
        let fixture = Fixture()
        let device = fixture.device
        let time = ManualBrightnessChecks()
        let control = try #require(fixture.control(wait: time.wait))
        try fixture.preferences.save(60, for: fixture.display)
        device.setFailingWrites(true)
        control.requestRead(.restore)
        await control.waitForIdle()
        #expect(control.error != nil)

        device.setFailingWrites(false)
        control.setPercent(20)
        await control.waitForIdle()
        time.finish()
        await control.waitForIdle(includingRestoreChecks: true)
        #expect(device.writes == [51])
        #expect(control.error == nil)
        #expect(try fixture.preferences.savedPercent(for: fixture.display) == 20)

        // With the checks over, a change made on the monitor is adopted.
        device.setReading(current: 30, maximum: 100)
        control.requestRead(.menuOpened)
        await control.waitForIdle()
        #expect(try fixture.preferences.savedPercent(for: fixture.display) == 30)
    }

    @Test func suspendInvalidatesAReadEvenIfResumedBeforeItFinishes() async throws {
        let fixture = Fixture()
        let control = try #require(fixture.control())
        try fixture.preferences.save(60, for: fixture.display)
        let started = AsyncStream<Void>.makeStream()
        let gate = DispatchSemaphore(value: 0)
        fixture.device.beforeNextRead {
            started.continuation.yield(())
            gate.wait()
        }
        control.requestRead(.menuOpened)
        var reads = started.stream.makeAsyncIterator()
        _ = await reads.next()
        control.suspend()
        control.resume()
        gate.signal()
        await control.waitForIdle()
        #expect(control.value == .loading)
        #expect(try fixture.preferences.savedPercent(for: fixture.display) == 60)
    }

    @Test func suspendDropsQueuedWritesAndRejectsUserInputUntilResume() async throws {
        let fixture = Fixture()
        let time = ManualBrightnessDelay()
        let control = try #require(fixture.control(wait: time.wait))
        control.requestRead(.displayChange)
        await control.waitForIdle()
        var intervals = time.intervals.makeAsyncIterator()

        control.setPercent(20)
        #expect(await intervals.next() == .milliseconds(100))
        control.setPercent(30)
        control.suspend()
        control.setEditing(true)
        control.setPercent(40)
        #expect(control.value == .available(percent: 30))
        control.resume()
        // Finish the write interval even when the assertions above fail under a mutation.
        await time.advanceRemainingIntervals()
        await control.waitForIdle()
        #expect(fixture.device.writes == [51])
        #expect(try fixture.preferences.savedPercent(for: fixture.display) == 20)
    }

    @Test func aDragHoldsTheRestoreAndReleasingItUnchangedResumesIt() async throws {
        let fixture = Fixture()
        let control = try #require(fixture.control())
        defer { control.suspend() }
        try fixture.preferences.save(60, for: fixture.display)
        fixture.device.setFailingWrites(true)
        control.requestRead(.restore)
        await control.waitForIdle()

        control.setEditing(true)
        fixture.device.setFailingWrites(false)
        control.requestRead(.displayChange)
        await control.waitForIdle()
        #expect(fixture.device.writes.isEmpty)
        control.setEditing(false)
        await control.waitForIdle()
        #expect(fixture.device.writes == [153])
        #expect(try fixture.preferences.savedPercent(for: fixture.display) == 60)
    }

    @Test func openingTheMenuReportsAControlLeftSuspendedByAMissedWake() async throws {
        let fixture = Fixture()
        let menu = BrightnessMenuModel(makeControl: { fixture.control(for: $0) })
        menu.displaysChanged([fixture.display])
        let row = try #require(menu.row(for: fixture.display))
        await row.control.waitForIdle()
        #expect(!menu.menuOpened())
        menu.suspend()
        #expect(row.suspended)
        #expect(menu.menuOpened())
        menu.displaysChanged([fixture.display])
        await row.control.waitForIdle()
        #expect(!row.suspended)
        #expect(!menu.menuOpened())
    }

    @Test func continuousSliderSendsWholePercentages() async throws {
        let fixture = Fixture()
        let menu = BrightnessMenuModel(makeControl: { fixture.control(for: $0) })
        menu.displaysChanged([fixture.display])
        let row = try #require(menu.row(for: fixture.display))
        await row.control.waitForIdle()
        row.setSliderPercent(33.6)
        await row.control.waitForIdle()
        #expect(row.value == .available(percent: 34))
        #expect(try fixture.preferences.savedPercent(for: fixture.display) == 34)
    }

    @Test func identicalMonitorsUseSeparatePortEntries() async throws {
        let first = ddcTestDisplay(id: 1, location: "dispext0", hasDuplicateIdentity: true)
        let second = ddcTestDisplay(id: 2, location: "dispext1", hasDuplicateIdentity: true)
        let fixture = Fixture(display: first)
        let firstControl = try #require(fixture.control())
        let secondControl = try #require(fixture.control(for: second))
        firstControl.requestRead(.displayChange)
        secondControl.requestRead(.displayChange)
        await firstControl.waitForIdle()
        await secondControl.waitForIdle()
        firstControl.setPercent(30)
        secondControl.setPercent(60)
        await firstControl.waitForIdle()
        await secondControl.waitForIdle()

        let returned = ddcTestDisplay(id: 3, location: "dispext0", hasDuplicateIdentity: true)
        #expect(try fixture.preferences.savedPercent(for: returned) == 30)
        #expect(try fixture.preferences.savedPercent(for: second) == 60)
        let returnedControl = try #require(fixture.control(for: returned))
        returnedControl.requestRead(.restore)
        await returnedControl.waitForIdle()
        #expect(fixture.device.writesByDisplay[returned.id] == [77])
        #expect(fixture.device.writesByDisplay[second.id] == [153])
    }
}

@MainActor
private final class Fixture {
    let display: DisplayInfo
    let url: URL
    let device = FakeBrightnessDevice()
    var preferences: BrightnessPreferences { BrightnessPreferences(url: url) }

    init(display: DisplayInfo = ddcTestDisplay(serial: 100)) {
        self.display = display
        let temp = ProcessInfo.processInfo.environment["TMPDIR"]
            .map { URL(filePath: $0, directoryHint: .isDirectory) } ?? FileManager.default.temporaryDirectory
        url = temp.appending(path: UUID().uuidString).appending(path: "brightness.json")
    }

    deinit {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    func control(
        for other: DisplayInfo? = nil, wait: @escaping @Sendable (Duration) async -> Void = Fixture.pauseRestoreChecks
    ) -> BrightnessControl? {
        BrightnessControl(display: other ?? display, preferences: preferences,
                          read: device.read, write: device.write, wait: wait)
    }

    nonisolated static func noWait(_ duration: Duration) async {}

    // Other waits pass at once; the checks after a reconnect run only in the tests that ask for them.
    nonisolated static func pauseRestoreChecks(_ duration: Duration) async {
        if duration == .seconds(2) { try? await Task.sleep(for: .seconds(3600)) }
    }
}

private final class FakeBrightnessDevice: Sendable {
    private struct State: Sendable {
        var reading = BrightnessReading(current: 128, maximum: 255)!
        var failRead = false
        var readCount = 0
        var failWrite = false
        var ignoreWrites = false
        var writes: [UInt16] = []
        var writesByDisplay: [UInt32: [UInt16]] = [:]
        var beforeRead: (@Sendable () -> Void)?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    var readCount: Int { state.withLock { $0.readCount } }
    var writes: [UInt16] { state.withLock { $0.writes } }
    var writesByDisplay: [UInt32: [UInt16]] { state.withLock { $0.writesByDisplay } }

    func read(_ display: DisplayInfo) -> Result<BrightnessReading, BrightnessReadFailure> {
        let (result, beforeRead): (Result<BrightnessReading, BrightnessReadFailure>, (@Sendable () -> Void)?) =
            state.withLock { state in
                state.readCount += 1
                defer { state.beforeRead = nil }
                return (state.failRead ? .failure(.noControl) : .success(state.reading), state.beforeRead)
            }
        beforeRead?()
        return result
    }

    func write(_ raw: UInt16, _ display: DisplayInfo) throws {
        try state.withLock {
            if $0.failWrite { throw CocoaError(.fileWriteUnknown) }
            if !$0.ignoreWrites { $0.reading = BrightnessReading(current: raw, maximum: $0.reading.maximum)! }
            $0.writes.append(raw)
            $0.writesByDisplay[display.id, default: []].append(raw)
        }
    }

    func setReading(current: UInt16, maximum: UInt16) {
        state.withLock { $0.reading = BrightnessReading(current: current, maximum: maximum)! }
    }

    func setFailingWrites(_ fail: Bool) {
        state.withLock { $0.failWrite = fail }
    }

    func setIgnoringWrites(_ ignore: Bool) {
        state.withLock { $0.ignoreWrites = ignore }
    }

    func setFailingReads(_ fail: Bool) {
        state.withLock { $0.failRead = fail }
    }

    func beforeNextRead(_ action: @escaping @Sendable () -> Void) {
        state.withLock { $0.beforeRead = action }
    }
}

/// Holds the checks after a restore until the test lets them run; every other wait passes at once.
private final class ManualBrightnessChecks: Sendable {
    private let open = OSAllocatedUnfairLock(initialState: false)

    func finish() { open.withLock { $0 = true } }

    @Sendable func wait(_ duration: Duration) async {
        guard duration == .seconds(2) else { return }
        while !open.withLock({ $0 }), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
    }
}

private actor ManualBrightnessDelay {
    private let observation = AsyncStream<Duration>.makeStream()
    nonisolated var intervals: AsyncStream<Duration> { observation.stream }
    private var waiting: CheckedContinuation<Void, Never>?
    private var automaticallyAdvance = false

    func wait(_ duration: Duration) async {
        guard !automaticallyAdvance else { return }
        await withCheckedContinuation { continuation in
            waiting = continuation
            observation.continuation.yield(duration)
        }
    }

    func advance() {
        waiting?.resume()
        waiting = nil
    }

    func advanceRemainingIntervals() {
        automaticallyAdvance = true
        advance()
    }
}
