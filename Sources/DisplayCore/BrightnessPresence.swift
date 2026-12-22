public enum BrightnessSleepSource: Hashable, Sendable {
    case system, screens
}

/// Receives settled display snapshots. Sleep and wake can each include both system and screen notifications.
public struct BrightnessPresence<Key: Hashable> {
    private var present: Set<Key>?
    private var removed: Set<Key> = []
    private var awaited: Set<Key> = []
    private var sleeping: Set<BrightnessSleepSource> = []
    private var settlingAfterWake = false

    public init() {}

    public var isSleeping: Bool { !sleeping.isEmpty }

    public mutating func didRemove(_ display: Key) {
        guard !isSleeping, !settlingAfterWake else { return }
        removed.insert(display)
    }

    public mutating func willSleep(_ source: BrightnessSleepSource) {
        sleeping.insert(source)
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
            awaited.subtract(displays)
        }
        guard let present else { return [] }
        if settlingAfterWake {
            awaited.formUnion(present.subtracting(displays))
            return []
        }
        return displays.subtracting(present.subtracting(removed)).subtracting(awaited)
    }
}
