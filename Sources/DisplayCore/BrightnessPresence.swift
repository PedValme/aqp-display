public enum BrightnessSleepSource: Hashable, Sendable {
    case system, screens
}

/// Receives settled display snapshots. Sleep and wake can each include both system and screen notifications.
public struct BrightnessPresence<Key: Hashable> {
    private var present: Set<Key>?
    private var removed: Set<Key> = []
    // Displays missing after a wake, by identity: one may return on another port.
    private var awaited: [AnyHashable] = []
    private var sleeping: Set<BrightnessSleepSource> = []
    private var settlingAfterWake = false
    private let identity: (Key) -> AnyHashable

    public init(identity: @escaping (Key) -> AnyHashable = { $0 }) {
        self.identity = identity
    }

    public var isSleeping: Bool { !sleeping.isEmpty }

    public mutating func didRemove(_ display: Key) {
        guard !isSleeping, !settlingAfterWake else { return }
        removed.insert(display)
    }

    public mutating func willSleep(_ source: BrightnessSleepSource) {
        sleeping.insert(source)
        // A display that left while awake is gone, not asleep: unplugging a closed laptop's only display puts the Mac
        // to sleep right after the removal (measured: 0.3 s).
        present?.subtract(removed)
        removed.removeAll()
    }

    public mutating func didWake(_ source: BrightnessSleepSource) {
        sleeping.remove(source)
        settlingAfterWake = true
        removed.removeAll()
    }

    /// Opening the menu proves the screens are awake even when a notification was missed.
    public mutating func menuOpened() -> Bool {
        guard isSleeping else { return false }
        sleeping.removeAll()
        settlingAfterWake = true
        removed.removeAll()
        return true
    }

    public mutating func settle(_ displays: Set<Key>) -> Set<Key> {
        guard !isSleeping else { return [] }
        defer {
            present = displays
            settlingAfterWake = false
            removed.removeAll()
        }
        guard let present else { return [] }
        if settlingAfterWake { awaited += present.subtracting(displays).map(identity) }
        return displays.subtracting(present.subtracting(removed)).filter { display in
            guard let index = awaited.firstIndex(of: identity(display)) else { return true }
            awaited.remove(at: index)
            return false
        }
    }
}
