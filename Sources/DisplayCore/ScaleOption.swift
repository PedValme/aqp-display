public struct PointsSize: Codable, Hashable, Sendable, CustomStringConvertible {
    public let width: Int
    public let height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    public var description: String { "\(width)x\(height)" }
}

public enum ScaleKind: String, Codable {
    case native, scaled
}

public struct ScaleSelection: Codable, Hashable, CustomStringConvertible {
    // Keep width and height at the top level so older versions can still read the size.
    private let width: Int
    private let height: Int
    public let isHiDPI: Bool?

    public init(size: PointsSize, isHiDPI: Bool? = nil) {
        width = size.width
        height = size.height
        self.isHiDPI = isHiDPI
    }

    public var size: PointsSize { PointsSize(width: width, height: height) }
    public var description: String { isHiDPI == false ? "\(size) · 1x" : size.description }

    public func matches(_ mode: DisplayModeInfo?) -> Bool {
        guard let mode else { return false }
        return size == mode.pointsSize && (isHiDPI == nil || isHiDPI == mode.isHiDPI)
    }

    public func option(for display: DisplayInfo) -> ScaleOption? {
        scaleOptions(for: display, show1xSizes: isHiDPI == false).first {
            $0.size == size && (isHiDPI == nil || $0.isHiDPI == isHiDPI)
        }
    }
}

extension DisplayModeInfo {
    public var pointsSize: PointsSize { PointsSize(width: pointsWidth, height: pointsHeight) }
    public var scaleSelection: ScaleSelection { ScaleSelection(size: pointsSize, isHiDPI: isHiDPI) }

    fileprivate var pixelArea: Double { Double(pixelWidth) * Double(pixelHeight) }

    fileprivate var pixelSize: PointsSize { PointsSize(width: pixelWidth, height: pixelHeight) }

    public func kind(nativePixelSize: PointsSize?) -> ScaleKind? {
        guard let nativePixelSize else { return nil }
        return pixelSize == nativePixelSize ? .native : .scaled
    }
}

public struct ScaleOption {
    public let size: PointsSize
    public let modes: [DisplayModeInfo]
    private let nativePixelSize: PointsSize?

    public var isHiDPI: Bool { modes.allSatisfy(\.isHiDPI) }
    public var selection: ScaleSelection { ScaleSelection(size: size, isHiDPI: isHiDPI) }
    public var label: String { selection.description }

    public var pointsWidth: Int { size.width }
    public var pointsHeight: Int { size.height }

    public func kind(current: DisplayModeInfo?) -> ScaleKind? {
        bestMode(for: self, current: current).kind(nativePixelSize: nativePixelSize)
    }

    fileprivate init(size: PointsSize, modes: [DisplayModeInfo], nativePixelSize: PointsSize?) {
        self.size = size
        self.modes = modes
        self.nativePixelSize = nativePixelSize
    }
}

public func scaleOptions(for display: DisplayInfo, show1xSizes: Bool = false) -> [ScaleOption] {
    guard let largest = display.modes
        .filter({ $0.pixelWidth > 0 && $0.pixelHeight > 0 })
        .max(by: { $0.pixelArea < $1.pixelArea })
    else { return [] }

    let usable = display.modes.filter { mode in
        guard mode.isUsableForDesktopGUI, mode.pointsWidth > 0, mode.pointsHeight > 0 else { return false }
        let scaledWidth = Double(mode.pointsWidth) * Double(largest.pixelHeight)
        let referenceWidth = Double(largest.pixelWidth) * Double(mode.pointsHeight)
        return abs(scaledWidth - referenceWidth) <= referenceWidth * 0.01
    }
    let hiDPI = usable.filter(\.isHiDPI)
    // HiDPI backing stores are capped by the GPU (7680 px wide on Pro/Max chips), so HiDPI scales stop short of the
    // native size (3840x1080 on a 5120x1440 panel). Above the widest HiDPI scale, offer the 1x modes up to native so
    // the slider covers 100 %.
    let widestHiDPI = hiDPI.map(\.pointsWidth).max() ?? 0
    let modes = show1xSizes || hiDPI.isEmpty
        ? usable : hiDPI + usable.filter { !$0.isHiDPI && $0.pointsWidth > widestHiDPI }
    return Dictionary(grouping: modes, by: \.scaleSelection)
        .map { ScaleOption(size: $0.key.size, modes: $0.value, nativePixelSize: display.nativePixelSize) }
        .sorted { ($0.pointsWidth, $0.pointsHeight, $0.isHiDPI ? 0 : 1)
            < ($1.pointsWidth, $1.pointsHeight, $1.isHiDPI ? 0 : 1) }
}

public func bestMode(for option: ScaleOption, current: DisplayModeInfo?) -> DisplayModeInfo {
    option.modes.max { lhs, rhs in
        let lhsMatches = lhs.refreshRate == current?.refreshRate
        let rhsMatches = rhs.refreshRate == current?.refreshRate
        if lhsMatches != rhsMatches { return rhsMatches }
        return (lhs.refreshRate, lhs.pixelArea) < (rhs.refreshRate, rhs.pixelArea)
    }! // Each option contains at least one mode from its size group.
}
