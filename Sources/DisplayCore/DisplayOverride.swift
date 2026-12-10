import Darwin
import Foundation

public struct OverrideEntry: Hashable, Comparable, CustomStringConvertible {
    public let width: UInt32
    public let height: UInt32
    public let isHiDPI: Bool

    private static let hiDPIFlags: [UInt32] = [0x00000009, 0x00200000]

    public init(width: UInt32, height: UInt32, isHiDPI: Bool = false) {
        self.width = width
        self.height = height
        self.isHiDPI = isHiDPI
    }

    public init(data: Data) throws {
        guard data.count == 8 || data.count == 16 else {
            throw OverrideFormatError.invalidEntryLength(data.count)
        }
        let words = data.withUnsafeBytes { bytes in
            stride(from: 0, to: bytes.count, by: 4).map {
                UInt32(bigEndian: bytes.loadUnaligned(fromByteOffset: $0, as: UInt32.self))
            }
        }
        let isHiDPI = words.count == 4
        guard !isHiDPI || words.dropFirst(2).elementsEqual(Self.hiDPIFlags) else {
            throw OverrideFormatError.invalidHiDPIFlags
        }
        self.init(width: words[0], height: words[1], isHiDPI: isHiDPI)
    }

    public var data: Data {
        var encoded = Data()
        let words = [width, height] + (isHiDPI ? Self.hiDPIFlags : [])
        for word in words {
            withUnsafeBytes(of: word.bigEndian) { encoded.append(contentsOf: $0) }
        }
        return encoded
    }

    public var description: String { "\(width)x\(height) (\(isHiDPI ? "HiDPI" : "plain"))" }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.width, lhs.height, lhs.isHiDPI ? 1 : 0) < (rhs.width, rhs.height, rhs.isHiDPI ? 1 : 0)
    }
}

public struct DisplayOverride: Equatable {
    public let vendor: UInt32
    public let product: UInt32
    public let entries: [OverrideEntry]
    private let properties: [String: Any]
    private let format: PropertyListSerialization.PropertyListFormat

    public var otherKeys: [String] {
        properties.keys.filter {
            $0 != Contents.CodingKeys.vendor.rawValue && $0 != Contents.CodingKeys.product.rawValue
        }.sorted()
    }

    public init(vendor: UInt32, product: UInt32, entries: [OverrideEntry]) {
        self.init(vendor: vendor, product: product, entries: entries, properties: [
            Contents.CodingKeys.vendor.rawValue: vendor,
            Contents.CodingKeys.product.rawValue: product,
        ], format: .xml)
    }

    private init(vendor: UInt32, product: UInt32, entries: [OverrideEntry], properties: [String: Any],
                 format: PropertyListSerialization.PropertyListFormat) {
        self.vendor = vendor
        self.product = product
        self.entries = entries
        self.properties = properties
        self.format = format
    }

    public init(propertyList data: Data) throws {
        let plist = try PropertyListDecoder().decode(Contents.self, from: data)
        var format = PropertyListSerialization.PropertyListFormat.xml
        guard var properties = try PropertyListSerialization.propertyList(from: data, format: &format) as? [String: Any]
        else { throw OverrideFormatError.invalidPropertyList }
        properties.removeValue(forKey: Contents.CodingKeys.resolutions.rawValue)
        self.init(vendor: plist.vendor, product: plist.product,
                  entries: try plist.resolutions.map(OverrideEntry.init(data:)), properties: properties,
                  format: format == .binary ? .binary : .xml)
    }

    public func replacingEntries(with entries: [OverrideEntry]) -> Self {
        Self(vendor: vendor, product: product, entries: entries, properties: properties, format: format)
    }

    public func propertyListData() throws -> Data {
        var plist = properties
        plist[Contents.CodingKeys.resolutions.rawValue] = entries.map(\.data)
        return try PropertyListSerialization.data(fromPropertyList: plist, format: format, options: 0)
    }

    public func writePropertyList(to url: URL) throws {
        try writeOverrideAtomically(propertyListData(), to: url)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.vendor == rhs.vendor && lhs.product == rhs.product && lhs.entries == rhs.entries
            && NSDictionary(dictionary: lhs.properties).isEqual(to: rhs.properties)
    }

    private struct Contents: Decodable {
        let vendor: UInt32
        let product: UInt32
        let resolutions: [Data]

        enum CodingKeys: String, CodingKey {
            case vendor = "DisplayVendorID"
            case product = "DisplayProductID"
            case resolutions = "scale-resolutions"
        }
    }
}

let systemOverrideDirectory = URL(filePath: "/Library/Displays/Contents/Resources/Overrides", directoryHint: .isDirectory)

public func overridePath(vendor: UInt32, product: UInt32) -> URL {
    overridePath(vendor: vendor, product: product, in: systemOverrideDirectory)
}

public func installedOverride(vendor: UInt32, product: UInt32) throws -> DisplayOverride? {
    let path = overridePath(vendor: vendor, product: product)
    guard let data = try overrideFileData(at: path) else { return nil }
    let displayOverride = try DisplayOverride(propertyList: data)
    guard displayOverride.vendor == vendor, displayOverride.product == product else {
        throw OverrideFormatError.displayIDMismatch(path)
    }
    return displayOverride
}

func overrideFileData(at url: URL) throws -> Data? {
    do {
        return try Data(contentsOf: url)
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
        return nil
    }
}

func writeOverrideAtomically(_ data: Data, to url: URL) throws {
    let temporary = url.deletingLastPathComponent().appending(path: ".aqp-display-\(UUID().uuidString).tmp")
    defer { try? FileManager.default.removeItem(at: temporary) }
    try data.write(to: temporary, options: .withoutOverwriting)
    // Place the temporary file beside the destination so the rename stays on one filesystem.
    guard rename(temporary.path, url.path) == 0 else {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
}

func overridePath(vendor: UInt32, product: UInt32, in directory: URL) -> URL {
    directory.appending(path: "DisplayVendorID-\(String(vendor, radix: 16))", directoryHint: .isDirectory)
        .appending(path: "DisplayProductID-\(String(product, radix: 16))", directoryHint: .notDirectory)
}

public struct OverrideDiff {
    public let added: [OverrideEntry]
    public let removed: [OverrideEntry]
    public var isEmpty: Bool { added.isEmpty && removed.isEmpty }

    public init(installed: [OverrideEntry], proposed: [OverrideEntry]) {
        let old = Set(installed)
        let new = Set(proposed)
        added = new.subtracting(old).sorted()
        removed = old.subtracting(new).sorted()
    }
}

enum OverrideFormatError: LocalizedError, Equatable {
    case invalidEntryLength(Int)
    case invalidHiDPIFlags
    case invalidPropertyList
    case displayIDMismatch(URL)
    case propertyListTooLarge(maximumBytes: Int)

    var errorDescription: String? {
        switch self {
        case let .invalidEntryLength(count): "An override entry must contain 8 or 16 bytes, found \(count)."
        case .invalidHiDPIFlags: "An override entry contains invalid HiDPI flags."
        case .invalidPropertyList: "An override property list must be a dictionary."
        case let .displayIDMismatch(url): "The display IDs in \(url.path) do not match its path."
        case let .propertyListTooLarge(maximumBytes): "The override property list exceeds the \(maximumBytes / 1024) KiB limit."
        }
    }
}
