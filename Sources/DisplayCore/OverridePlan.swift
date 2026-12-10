import Foundation

public struct OverridePlan {
    public let entries: [OverrideEntry]

    public init(
        nativeWidth: UInt32,
        nativeHeight: UInt32,
        minWidth: UInt32? = nil,
        plainStep: UInt32? = nil,
        hiDPIFrom: UInt32? = nil,
        hiDPIStep: UInt32? = nil,
        maxWidth: UInt32? = nil
    ) throws {
        guard nativeWidth > 0, nativeHeight > 0 else { throw OverridePlanError.invalidNativeSize }
        let minWidth = UInt64(minWidth ?? max(1, nativeWidth / 2))
        let maxWidth = maxWidth.map(UInt64.init) ?? UInt64(nativeWidth) * 2
        let hiDPIFrom = UInt64(hiDPIFrom ?? nativeWidth)
        let plainStep = UInt64(plainStep ?? 32)
        let hiDPIStep = UInt64(hiDPIStep ?? 64)
        guard minWidth > 0, minWidth <= maxWidth, maxWidth <= UInt32.max,
              hiDPIFrom > 0, plainStep > 0, hiDPIStep > 0 else { throw OverridePlanError.invalidParameters }

        let lastPlain = min(maxWidth, hiDPIFrom - 1)
        let firstHiDPI = max(minWidth, hiDPIFrom)
        let plainWidths = stride(from: Int(minWidth), through: Int(lastPlain), by: Int(plainStep))
        let hiDPIWidths = stride(from: Int(firstHiDPI), through: Int(maxWidth), by: Int(hiDPIStep))
        // Bound allocation even when the CLI is given one-pixel steps over billions of widths.
        let plainCount = minWidth > lastPlain ? 0 : (lastPlain - minWidth) / plainStep + 1
        let hiDPICount = firstHiDPI > maxWidth ? 0 : (maxWidth - firstHiDPI) / hiDPIStep + 1
        guard plainCount + 2 * hiDPICount <= 65_536 else { throw OverridePlanError.tooManyEntries }

        func plainEntry(_ width: Int) throws -> OverrideEntry {
            // Round to nearest with ties up, using the native pixel aspect ratio.
            let height = (UInt64(width) * UInt64(nativeHeight) + UInt64(nativeWidth / 2)) / UInt64(nativeWidth)
            guard height > 0, let height = UInt32(exactly: height) else { throw OverridePlanError.invalidHeight }
            return OverrideEntry(width: UInt32(width), height: height)
        }

        var entries = try plainWidths.map(plainEntry)
        for width in hiDPIWidths {
            let plain = try plainEntry(width)
            entries.append(plain)
            entries.append(OverrideEntry(width: plain.width, height: plain.height, isHiDPI: true))
        }
        self.entries = entries
    }
}

public enum OverridePlanError: LocalizedError {
    case invalidNativeSize
    case invalidParameters
    case tooManyEntries
    case invalidHeight

    public var errorDescription: String? {
        switch self {
        case .invalidNativeSize: "A positive native pixel size is required."
        case .invalidParameters: "Widths and steps must be positive, with the minimum width at or below the maximum."
        case .tooManyEntries: "The plan would generate more than 65,536 entries. Narrow the width range or increase the steps."
        case .invalidHeight: "The plan would generate a height outside the positive UInt32 pixel range."
        }
    }
}
