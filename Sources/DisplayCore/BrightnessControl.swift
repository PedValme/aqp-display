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
        var editing = false
    }

    // The transport and its synchronous calls stay on a worker queue. Serial access also covers
    // the gap between replacing a disconnected control and its previous operation finishing.
    private static let worker = DispatchQueue(label: "aqp-display.brightness", qos: .userInitiated)

    public private(set) var value: Value = .loading
    public private(set) var error: String?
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
    private var suspended = false
    private var pendingRead: ReadReason?
    private var pendingWrite: Write?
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
        revision.withLock {
            $0.connection += 1
            $0.editing = false
        }
        pendingRead = nil
        pendingWrite = nil
        editing = false
        changedDuringEdit = false
    }

    public func resume() {
        suspended = false
    }

    public func requestRead(_ reason: ReadReason) {
        guard !suspended else { return }
        if let pendingRead, pendingRead.rawValue >= reason.rawValue { return }
        pendingRead = reason
        start()
    }

    public func setEditing(_ active: Bool) {
        guard !suspended, editing != active else { return }
        editing = active
        revision.withLock { $0.editing = active }
        if active {
            changedDuringEdit = false
            if pendingWrite?.restoring == true { pendingWrite = nil }
        } else if changedDuringEdit, case let .available(percent) = value {
            setPercent(percent)
        }
        start()
    }

    public func setPercent(_ percent: Double) {
        guard !suspended, let reading, percent.isFinite else { return }
        let percent = min(100, max(0, percent))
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
    func waitForIdle() async {
        await task?.value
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
        let (result, saved) = await Self.offMain { [read, display, preferences] in
            let result = read(display)
            let saved = reason == .reconnect ? try? preferences.savedPercent(for: display) : nil
            return (result, saved)
        }
        guard !editing, revision.withLock({ $0 == stamp }) else { return }
        switch result {
        case let .failure(failure):
            reading = nil
            value = .unavailable(failure)
        case let .success(reading):
            self.reading = reading
            value = .available(percent: reading.percent)
            if let saved, (0...100).contains(saved), reading.current != reading.rawValue(for: saved) {
                pendingWrite = Write(percent: saved, raw: reading.rawValue(for: saved), save: false, restoring: true)
            } else if reason == .menuOpened {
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

    private func performWrite(_ next: Write) async {
        let stamp = revision.withLock { $0 }
        let result: WriteResult = await Self.offMain { [display, write, preferences, revision] in
            guard revision.withLock({
                $0.connection == stamp.connection && $0.input == stamp.input && !(next.restoring && $0.editing)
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
        guard revision.withLock({ $0.connection == stamp.connection }) else { return }
        switch result {
        case .skipped: return
        case .failure(let message): error = message
        case .success:
            error = nil
            if next.restoring, !editing, revision.withLock({ $0.input == stamp.input }) {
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
