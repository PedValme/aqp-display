import Foundation
import os

/// Runs one operation at a time and retains only the newest requested slider value.
@MainActor
public final class BrightnessControl {
    public enum ReadReason: Int, Sendable {
        case displayChange, menuOpened, restore
    }

    public enum Value: Equatable {
        case loading
        case available(percent: Double)
        case unavailable(BrightnessReadFailure)
    }

    private struct Write: Sendable {
        let percent: Double
        let raw: UInt16
        let save: Bool
        var restoring = false
    }

    private enum WriteResult: Sendable {
        case skipped
        case success
        case failure(String)
    }

    private struct Revision: Equatable, Sendable {
        var connection = 0
        var input = 0
        var edit = 0
    }

    // The transport and its synchronous calls stay on a worker queue. Serial access also covers
    // the gap between replacing a disconnected control and its previous operation finishing.
    private static let worker = DispatchQueue(label: "aqp-display.brightness", qos: .userInitiated)

    public private(set) var value: Value = .loading
    public private(set) var error: String?
    public private(set) var suspended = false
    public var onChange: (() -> Void)?

    private let display: DisplayInfo
    private let preferences: BrightnessPreferences
    private let read: @Sendable (DisplayInfo) -> Result<BrightnessReading, BrightnessReadFailure>
    private let write: @Sendable (UInt16, DisplayInfo) throws -> Void
    private let wait: @Sendable (Duration) async -> Void
    private let revision = OSAllocatedUnfairLock(initialState: Revision())
    private var reading: BrightnessReading?
    private var editing = false
    private var changedDuringEdit = false
    private var pendingRead: ReadReason?
    private var pendingWrite: Write?
    // After a launch, wake or reconnect the saved level is checked every two seconds for about twenty: a monitor can
    // be slow to answer, or load its own preset seconds after it came back (measured: about eight seconds).
    private static let restoreChecks = 10
    private var restoreChecksRemaining: Int?
    private var restoreReached = false
    // The slider moved or was held during the checks: they start again for the level it leaves.
    private var checksInterrupted = false
    // A restore ended without reaching the monitor: its own level must not replace the saved one.
    private var keepsSavedValue = false
    private var restoreCheck: Task<Void, Never>?
    private var task: Task<Void, Never>?

    public init?(
        display: DisplayInfo,
        preferences: BrightnessPreferences = BrightnessPreferences(),
        read: @escaping @Sendable (DisplayInfo) -> Result<BrightnessReading, BrightnessReadFailure> = DDCBrightness.read,
        write: @escaping @Sendable (UInt16, DisplayInfo) throws -> Void = DDCBrightness.write,
        wait: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        guard !display.isBuiltin else { return nil }
        self.display = display
        self.preferences = preferences
        self.read = read
        self.write = write
        self.wait = wait
    }

    public func matches(_ other: DisplayInfo) -> Bool {
        display.id == other.id && !other.isBuiltin && display.location == other.location
            && display.hasDuplicateIdentity == other.hasDuplicateIdentity
            && display.preferenceKey == other.preferenceKey
    }

    public func suspend() {
        suspended = true
        revision.withLock { $0.connection += 1 }
        pendingRead = nil
        pendingWrite = nil
        abandonRestore()
        checksInterrupted = false
        editing = false
        changedDuringEdit = false
        onChange?()
    }

    public func resume() {
        guard suspended else { return }
        suspended = false
        onChange?()
    }

    public func requestRead(_ reason: ReadReason) {
        guard !suspended else { return }
        if reason == .restore, !editing {
            restoreChecksRemaining = Self.restoreChecks
            restoreReached = false
            keepsSavedValue = false
        }
        if let pendingRead, pendingRead.rawValue >= reason.rawValue { return }
        pendingRead = reason
        start()
    }

    public func setEditing(_ active: Bool) {
        guard !suspended, editing != active else { return }
        editing = active
        revision.withLock { $0.edit += 1 }
        if active {
            changedDuringEdit = false
            interruptChecks()
        } else if changedDuringEdit, case let .available(percent) = value {
            setPercent(percent)
        } else if checksInterrupted {
            checksInterrupted = false
            requestRead(.restore)
        }
        start()
    }

    public func setPercent(_ percent: Double) {
        guard !suspended, let reading, percent.isFinite else { return }
        let percent = min(100, max(0, percent))
        interruptChecks()
        keepsSavedValue = false
        revision.withLock { $0.input += 1 }
        value = .available(percent: percent)
        changedDuringEdit = editing
        pendingWrite = Write(percent: percent, raw: reading.rawValue(for: percent), save: !editing)
        onChange?()
        start()
    }

    private func start() {
        guard task == nil else { return }
        task = Task {
            await drain()
            task = nil
        }
    }

    // Used by tests with an injected clock and device.
    func waitForIdle(includingRestoreChecks: Bool = false) async {
        while let work = task ?? (includingRestoreChecks ? restoreCheck : nil) {
            await work.value
        }
    }

    private func drain() async {
        while !suspended {
            if let next = pendingWrite {
                pendingWrite = nil
                await performWrite(next)
                // Leave the pending value in its single slot until the interval has passed.
                await wait(.milliseconds(100))
            } else if !editing, let reason = pendingRead {
                pendingRead = nil
                await performRead(reason)
            } else {
                return
            }
        }
    }

    private func performRead(_ reason: ReadReason) async {
        let stamp = revision.withLock { $0 }
        let restoring = restoreChecksRemaining != nil
        cancelCheck()
        let (result, saved) = await Self.offMain { [read, display, preferences] in
            let result = read(display)
            let saved = restoring ? try? preferences.savedPercent(for: display) : nil
            return (result, saved.flatMap { (0...100).contains($0) ? $0 : nil })
        }
        guard !editing, revision.withLock({ $0 == stamp }) else { return }
        if restoring, saved == nil {
            cancelRestore()
        }
        switch result {
        case let .failure(failure):
            reading = nil
            value = .unavailable(failure)
            scheduleRestoreCheck()
        case let .success(reading):
            self.reading = reading
            value = .available(percent: reading.percent)
            if restoreChecksRemaining != nil, let saved {
                let raw = reading.rawValue(for: saved)
                if reading.current == raw {
                    restoreReached = true
                    error = nil
                    scheduleRestoreCheck()
                } else {
                    restoreReached = false
                    pendingWrite = Write(percent: saved, raw: raw, save: false, restoring: true)
                }
            } else if !restoring, restoreChecksRemaining == nil, !keepsSavedValue, reason == .menuOpened {
                onChange?()
                await Self.offMain { [display, preferences, revision] in
                    guard revision.withLock({ $0 == stamp }) else { return }
                    try? preferences.adopt(reading.percent, for: display)
                }
                return
            }
        }
        onChange?()
    }

    private func interruptChecks() {
        if restoreChecksRemaining != nil { checksInterrupted = true }
        cancelRestore()
    }

    private func abandonRestore() {
        if restoreChecksRemaining != nil { keepsSavedValue = !restoreReached }
        cancelRestore()
    }

    private func cancelRestore() {
        restoreChecksRemaining = nil
        if pendingWrite?.restoring == true { pendingWrite = nil }
        cancelCheck()
    }

    private func cancelCheck() {
        restoreCheck?.cancel()
        restoreCheck = nil
    }

    private func scheduleRestoreCheck() {
        guard let remaining = restoreChecksRemaining, restoreCheck == nil else { return }
        guard remaining > 0 else {
            abandonRestore()
            return
        }
        // The delay lives outside the drain so reads and slider writes can run during it.
        restoreCheck = Task { [weak self, wait] in
            await wait(.seconds(2))
            guard !Task.isCancelled, let self else { return }
            restoreCheck = nil
            restoreChecksRemaining = remaining - 1
            requestRead(.displayChange)
        }
    }

    private func performWrite(_ next: Write) async {
        let stamp = revision.withLock { $0 }
        let result: WriteResult = await Self.offMain { [display, write, preferences, revision] in
            guard revision.withLock({
                $0.connection == stamp.connection && $0.input == stamp.input
                    && (!next.restoring || $0.edit == stamp.edit)
            }) else { return .skipped }
            do {
                try write(next.raw, display)
            } catch {
                return .failure("Could not change brightness.")
            }
            if next.save {
                do {
                    try preferences.save(next.percent, for: display)
                } catch {
                    return .failure("Could not save brightness.")
                }
            }
            return .success
        }
        guard revision.withLock({
            $0.connection == stamp.connection && (!next.restoring || $0 == stamp)
        }) else { return }
        switch result {
        case .skipped: return
        case .failure(let message):
            error = message
            if next.restoring {
                scheduleRestoreCheck()
            } else if checksInterrupted, !editing, pendingWrite == nil {
                // The move did not take: go back to looking after the saved level.
                checksInterrupted = false
                requestRead(.restore)
            }
        case .success:
            error = nil
            if next.restoring {
                // Only a matching read says it reached the monitor: some accept a write and ignore it.
                value = .available(percent: next.percent)
                scheduleRestoreCheck()
            } else if next.save, checksInterrupted, !editing, revision.withLock({ $0.input == stamp.input }) {
                checksInterrupted = false
                restoreChecksRemaining = Self.restoreChecks
                restoreReached = false
                scheduleRestoreCheck()
            }
        }
        onChange?()
    }

    private static func offMain<T: Sendable>(_ operation: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            worker.async {
                continuation.resume(returning: operation())
            }
        }
    }
}
