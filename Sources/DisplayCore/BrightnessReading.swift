public struct BrightnessReading: Equatable, Sendable {
    public let current: UInt16
    public let maximum: UInt16

    public init?(current: UInt16, maximum: UInt16) {
        guard maximum > 0 else { return nil }
        self.current = min(current, maximum)
        self.maximum = maximum
    }

    public var percent: Double { Double(current) * 100 / Double(maximum) }

    public func rawValue(for percent: Double) -> UInt16 {
        UInt16((min(100, max(0, percent)) * Double(maximum) / 100).rounded())
    }
}

public enum BrightnessReadFailure: Error, Equatable, Sendable {
    case noControl
    case noReport

    public var message: String {
        switch self {
        case .noControl: "This monitor doesn't accept brightness control."
        case .noReport: "This monitor doesn't report its brightness."
        }
    }
}
