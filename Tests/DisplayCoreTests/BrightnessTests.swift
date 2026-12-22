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

    @Test func reconnectWritesOnlyADifferingSavedValue() async throws {
        let fixture = Fixture()
        let control = try #require(fixture.control())
        fixture.device.setReading(current: 4, maximum: 8)
        control.requestRead(.reconnect)
        await control.waitForIdle()
        #expect(fixture.device.writes.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.url.path))

        try fixture.preferences.save(50, for: fixture.display)
        control.requestRead(.reconnect)
        await control.waitForIdle()
        #expect(fixture.device.writes.isEmpty)

        fixture.device.setReading(current: 2, maximum: 8)
        control.requestRead(.reconnect)
        await control.waitForIdle()
        #expect(fixture.device.writes == [4])
        #expect(control.value == .available(percent: 50))
        #expect(try fixture.preferences.savedPercent(for: fixture.display) == 50)
    }

    @Test func launchAndSleepTransitionsNeverRestoreBrightness() async throws {
        let fixture = Fixture()
        let control = try #require(fixture.control())
        let id = fixture.display.id
        var presence = BrightnessPresence<UInt32>()
        try fixture.preferences.save(60, for: fixture.display)

        func settle(_ ids: Set<UInt32>) async {
            let returned = presence.settle(ids)
            if ids.contains(id) {
                control.requestRead(returned.contains(id) ? .reconnect : .displayChange)
                await control.waitForIdle()
            }
        }

        await settle([id])
        presence.willSleep(.system)
        presence.didWake(.system)
        await settle([id])
        presence.willSleep(.screens)
        presence.willSleep(.system)
        presence.didRemove(id)
        await settle([])
        presence.didWake(.system)
        await settle([])
        presence.didWake(.screens)
        presence.didRemove(id)
        await settle([id])
        #expect(fixture.device.writes.isEmpty)

        // Both a debounced removal and a removal/return within one debounce are reconnects while awake.
        await settle([])
        await settle([id])
        presence.didRemove(id)
        await settle([id])
        #expect(fixture.device.writes == [153, 153])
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
        returnedControl.requestRead(.reconnect)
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
        for other: DisplayInfo? = nil, wait: @escaping @Sendable (Duration) async -> Void = { _ in }
    ) -> BrightnessControl? {
        BrightnessControl(display: other ?? display, preferences: preferences,
                          read: device.read, write: device.write, wait: wait)
    }
}

private final class FakeBrightnessDevice: Sendable {
    private struct State: Sendable {
        var reading = BrightnessReading(current: 128, maximum: 255)!
        var failWrite = false
        var writes: [UInt16] = []
        var writesByDisplay: [UInt32: [UInt16]] = [:]
        var beforeRead: (@Sendable () -> Void)?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    var writes: [UInt16] { state.withLock { $0.writes } }
    var writesByDisplay: [UInt32: [UInt16]] { state.withLock { $0.writesByDisplay } }

    func read(_ display: DisplayInfo) -> Result<BrightnessReading, BrightnessReadFailure> {
        let (reading, beforeRead) = state.withLock { state in
            defer { state.beforeRead = nil }
            return (state.reading, state.beforeRead)
        }
        beforeRead?()
        return .success(reading)
    }

    func write(_ raw: UInt16, _ display: DisplayInfo) throws {
        try state.withLock {
            if $0.failWrite { throw CocoaError(.fileWriteUnknown) }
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

    func beforeNextRead(_ action: @escaping @Sendable () -> Void) {
        state.withLock { $0.beforeRead = action }
    }
}

private actor ManualBrightnessDelay {
    private let observation = AsyncStream<Duration>.makeStream()
    nonisolated var intervals: AsyncStream<Duration> { observation.stream }
    private var waiting: CheckedContinuation<Void, Never>?

    func wait(_ duration: Duration) async {
        await withCheckedContinuation { continuation in
            waiting = continuation
            observation.continuation.yield(duration)
        }
    }

    func advance() {
        waiting?.resume()
        waiting = nil
    }
}
