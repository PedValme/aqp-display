import CoreGraphics

public struct DisplayInfo: Codable, Sendable {
    public let id: CGDirectDisplayID
    public let name: String
    public let vendor: UInt32
    public let product: UInt32
    public let serial: UInt32
    public let isMain: Bool
    public let isBuiltin: Bool
    public let currentMode: DisplayModeInfo?
    public let modes: [DisplayModeInfo]
    public let nativePixelSize: PointsSize?
    public let location: String?
    // Older display JSON has no online identity information.
    let hasDuplicateIdentity: Bool?

    public var currentScaleKind: ScaleKind? { currentMode?.kind(nativePixelSize: nativePixelSize) }

    public init(
        id: CGDirectDisplayID,
        name: String,
        vendor: UInt32,
        product: UInt32,
        serial: UInt32,
        isMain: Bool,
        isBuiltin: Bool,
        currentMode: DisplayModeInfo?,
        modes: [DisplayModeInfo],
        nativePixelSize: PointsSize? = nil,
        location: String? = nil,
        hasDuplicateIdentity: Bool = false
    ) {
        self.id = id
        self.name = name
        self.vendor = vendor
        self.product = product
        self.serial = serial
        self.isMain = isMain
        self.isBuiltin = isBuiltin
        self.currentMode = currentMode
        self.modes = modes
        self.nativePixelSize = nativePixelSize
        self.location = location
        self.hasDuplicateIdentity = hasDuplicateIdentity ? true : nil
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, vendor, product, serial, isMain, isBuiltin, currentMode, modes, nativePixelSize
        case location, hasDuplicateIdentity
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(name, forKey: .name)
        try values.encode(vendor, forKey: .vendor)
        try values.encode(product, forKey: .product)
        try values.encode(serial, forKey: .serial)
        try values.encode(isMain, forKey: .isMain)
        try values.encode(isBuiltin, forKey: .isBuiltin)
        if let currentMode {
            try currentMode.encode(to: values.superEncoder(forKey: .currentMode), kind: currentScaleKind)
        } else {
            try values.encodeNil(forKey: .currentMode)
        }
        try values.encode(modes, forKey: .modes)
        try values.encodeIfPresent(nativePixelSize, forKey: .nativePixelSize)
        try values.encodeIfPresent(location, forKey: .location)
        try values.encodeIfPresent(hasDuplicateIdentity, forKey: .hasDuplicateIdentity)
    }
}

public struct DisplayModeInfo: Codable, Sendable {
    public let ioDisplayModeID: Int32
    public let pointsWidth: Int
    public let pointsHeight: Int
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let refreshRate: Double
    public let isUsableForDesktopGUI: Bool

    public var isHiDPI: Bool { pixelWidth > pointsWidth }

    public init(
        ioDisplayModeID: Int32,
        pointsWidth: Int,
        pointsHeight: Int,
        pixelWidth: Int,
        pixelHeight: Int,
        refreshRate: Double,
        isUsableForDesktopGUI: Bool
    ) {
        self.ioDisplayModeID = ioDisplayModeID
        self.pointsWidth = pointsWidth
        self.pointsHeight = pointsHeight
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.refreshRate = refreshRate
        self.isUsableForDesktopGUI = isUsableForDesktopGUI
    }

    private enum CodingKeys: String, CodingKey {
        case ioDisplayModeID, pointsWidth, pointsHeight, pixelWidth, pixelHeight, refreshRate
        case isHiDPI, isUsableForDesktopGUI, kind
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            ioDisplayModeID: try values.decode(Int32.self, forKey: .ioDisplayModeID),
            pointsWidth: try values.decode(Int.self, forKey: .pointsWidth),
            pointsHeight: try values.decode(Int.self, forKey: .pointsHeight),
            pixelWidth: try values.decode(Int.self, forKey: .pixelWidth),
            pixelHeight: try values.decode(Int.self, forKey: .pixelHeight),
            refreshRate: try values.decode(Double.self, forKey: .refreshRate),
            isUsableForDesktopGUI: try values.decode(Bool.self, forKey: .isUsableForDesktopGUI)
        )
    }

    public func encode(to encoder: any Encoder) throws {
        try encode(to: encoder, kind: nil)
    }

    fileprivate func encode(to encoder: any Encoder, kind: ScaleKind?) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(ioDisplayModeID, forKey: .ioDisplayModeID)
        try values.encode(pointsWidth, forKey: .pointsWidth)
        try values.encode(pointsHeight, forKey: .pointsHeight)
        try values.encode(pixelWidth, forKey: .pixelWidth)
        try values.encode(pixelHeight, forKey: .pixelHeight)
        try values.encode(refreshRate, forKey: .refreshRate)
        try values.encode(isHiDPI, forKey: .isHiDPI)
        try values.encode(isUsableForDesktopGUI, forKey: .isUsableForDesktopGUI)
        try values.encodeIfPresent(kind, forKey: .kind)
    }
}
