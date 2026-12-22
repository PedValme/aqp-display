public enum BrightnessSleepSource: Hashable, Sendable {
    case system, screens
}

/// Receives settled display snapshots. Sleep and wake can each include both system and screen notifications.
public struct BrightnessPresence<Key: Hashable> {
    private var present: Set<Key>?
    private var removed: Set<Key> = []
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

    public mutating func settle(_ displays: Set<Key>) -> Set<Key> {
        guard !isSleeping else { return [] }
        defer {
            present = displays
            settlingAfterWake = false
            removed.removeAll()
        }
        guard let present, !settlingAfterWake else { return [] }
        return displays.subtracting(present.subtracting(removed))
    }
}
