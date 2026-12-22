import Foundation
import os

/// Runs one operation at a time and retains only the newest requested slider value.
@MainActor
public final class BrightnessControl {
    public enum ReadReason: Int, Sendable {
        case displayChange, menuOpened, reconnect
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
    private var readMenuOnResume = false
    private var pendingRead: ReadReason?
    private var pendingWrite: Write?
    private var restoreRetriesRemaining: Int?
    // A restore ended without reaching the monitor: its own level must not replace the saved one.
    private var keepsSavedValue = false
    private var restoreRetry: Task<Void, Never>?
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
        editing = false
        changedDuringEdit = false
        onChange?()
    }

    public func resume() {
        guard suspended else { return }
        suspended = false
        if readMenuOnResume {
            readMenuOnResume = false
            requestRead(.menuOpened)
        }
        onChange?()
    }

    public func requestRead(_ reason: ReadReason) {
        if suspended {
            if reason == .menuOpened { readMenuOnResume = true }
            return
        }
        if reason == .reconnect, !editing {
            restoreRetriesRemaining = 3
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
            abandonRestore()
        } else if changedDuringEdit, case let .available(percent) = value {
            setPercent(percent)
        }
        start()
    }

    public func setPercent(_ percent: Double) {
        guard !suspended, let reading, percent.isFinite else { return }
        let percent = min(100, max(0, percent))
        cancelRestore()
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
    func waitForIdle(includingRestoreRetries: Bool = false) async {
        while let work = task ?? (includingRestoreRetries ? restoreRetry : nil) {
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
        let restoring = restoreRetriesRemaining != nil
        cancelRetry()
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
            scheduleRestoreRetry()
        case let .success(reading):
            self.reading = reading
            value = .available(percent: reading.percent)
            if restoreRetriesRemaining != nil, let saved {
                let raw = reading.rawValue(for: saved)
                if reading.current == raw {
                    cancelRestore()
                    error = nil
                } else {
                    pendingWrite = Write(percent: saved, raw: raw, save: false, restoring: true)
                }
            } else if !restoring, restoreRetriesRemaining == nil, !keepsSavedValue, reason == .menuOpened {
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

    private func abandonRestore() {
        if restoreRetriesRemaining != nil { keepsSavedValue = true }
        cancelRestore()
    }

    private func cancelRestore() {
        restoreRetriesRemaining = nil
        if pendingWrite?.restoring == true { pendingWrite = nil }
        cancelRetry()
    }

    private func cancelRetry() {
        restoreRetry?.cancel()
        restoreRetry = nil
    }

    private func scheduleRestoreRetry() {
        guard let remaining = restoreRetriesRemaining, restoreRetry == nil else { return }
        guard remaining > 0 else {
            abandonRestore()
            return
        }
        // The retry delay lives outside the drain so reads and slider writes can run during it.
        restoreRetry = Task { [weak self, wait] in
            await wait(.seconds(2))
            guard !Task.isCancelled, let self else { return }
            restoreRetry = nil
            restoreRetriesRemaining = remaining - 1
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
            if next.restoring { scheduleRestoreRetry() }
        case .success:
            error = nil
            if next.restoring {
                cancelRestore()
                value = .available(percent: next.percent)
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
