import AppKit
import CoreGraphics
import IOKit.graphics

public protocol DisplayProvider {
    @MainActor func displays() throws -> [DisplayInfo]
}

struct NativeSizeMode {
    let pixelSize: PointsSize
    let pointsSize: PointsSize
    let isNative: Bool
}

func detectNativePixelSize(from modes: [NativeSizeMode]) -> PointsSize? {
    let validModes = modes.filter { $0.pixelSize.width > 0 && $0.pixelSize.height > 0 }
    let nativeSizes = Set(validModes.filter(\.isNative).map(\.pixelSize))
    if nativeSizes.count == 1 { return nativeSizes.first }

    return validModes.filter { $0.pixelSize == $0.pointsSize }
        .map(\.pixelSize)
        .max { Double($0.width) * Double($0.height) < Double($1.width) * Double($1.height) }
}

/// Modes are reported as rotated, but a display override describes the panel as built, so undo a quarter turn.
func unrotatedPanelSize(_ size: PointsSize, rotation: Double) -> PointsSize {
    let turns = Int((rotation / 90).rounded())
    return turns.isMultiple(of: 2) ? size : PointsSize(width: size.height, height: size.width)
}

public struct CoreGraphicsDisplayProvider: DisplayProvider {
    public init() {}

    public func currentMode(for display: CGDirectDisplayID) -> DisplayModeInfo? {
        CGDisplayCopyDisplayMode(display).map(DisplayModeInfo.init)
    }

    /// The panel's native size for a display override, whatever the display's current rotation.
    public func nativePixelSize(for display: DisplayInfo) -> (width: UInt32, height: UInt32)? {
        let size = (display.nativePixelSize ?? Self.nativePixelSize(modes: displayModes(for: display.id)))
            .map { unrotatedPanelSize($0, rotation: CGDisplayRotation(display.id)) }
        guard let size, let width = UInt32(exactly: size.width), let height = UInt32(exactly: size.height)
        else { return nil }
        return (width, height)
    }

    private static func nativePixelSize(modes: [CGDisplayMode]) -> PointsSize? {
        detectNativePixelSize(from: modes.map { mode in
            NativeSizeMode(
                pixelSize: PointsSize(width: mode.pixelWidth, height: mode.pixelHeight),
                pointsSize: PointsSize(width: mode.width, height: mode.height),
                isNative: mode.ioFlags & UInt32(kDisplayModeNativeFlag) != 0
            )
        })
    }

    @MainActor
    public func displays() throws -> [DisplayInfo] {
        let ids = try onlineDisplayIDs()
        guard !ids.isEmpty else { return [] }

        let screens = NSScreen.screens
        let screenNumberKey = NSDeviceDescriptionKey("NSScreenNumber")
        let online = ids.map { id in
            (id: id, identity: EDIDIdentity(displayID: id), location: DisplayLocation.forDisplay(id))
        }
        let byIdentity = Dictionary(grouping: online, by: \.identity)
        let byLocation = Dictionary(grouping: online, by: \.location)

        return online.map { id, identity, location in
            let screen = screens.first {
                ($0.deviceDescription[screenNumberKey] as? NSNumber)?.uint32Value == id
            }
            let vendor = identity.vendor
            let product = identity.product
            let modes = displayModes(for: id)
            // A controller shared by online displays cannot identify either port.
            let uniqueLocation = byLocation[location]?.count == 1 ? location : nil

            return DisplayInfo(
                id: id,
                name: screen?.localizedName ?? "Display \(id)",
                vendor: vendor,
                product: product,
                serial: identity.serial,
                isMain: CGDisplayIsMain(id) != 0,
                isBuiltin: CGDisplayIsBuiltin(id) != 0,
                currentMode: currentMode(for: id),
                modes: modes.map(DisplayModeInfo.init),
                nativePixelSize: Self.nativePixelSize(modes: modes),
                location: uniqueLocation,
                hasDuplicateIdentity: (byIdentity[identity]?.count ?? 0) > 1
            )
        }
    }
}

func onlineDisplayIDs() throws -> [CGDirectDisplayID] {
    var count: UInt32 = 0
    let countStatus = CGGetOnlineDisplayList(0, nil, &count)
    guard countStatus == .success else { throw DisplayListError(code: countStatus) }
    guard count > 0 else { return [] }

    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    let listStatus = CGGetOnlineDisplayList(count, &ids, &count)
    guard listStatus == .success else { throw DisplayListError(code: listStatus) }
    return Array(ids.prefix(Int(count)))
}

extension EDIDIdentity {
    init(displayID: CGDirectDisplayID) {
        self.init(vendor: CGDisplayVendorNumber(displayID), product: CGDisplayModelNumber(displayID),
                  serial: CGDisplaySerialNumber(displayID))
    }
}

private struct DisplayListError: LocalizedError {
    let code: CGError

    var errorDescription: String? { "Could not list online displays (Core Graphics error \(code.rawValue))." }
}

func displayModes(for id: CGDirectDisplayID) -> [CGDisplayMode] {
    let options = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
    return CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] ?? []
}

extension DisplayModeInfo {
    init(_ mode: CGDisplayMode) {
        self.init(
            ioDisplayModeID: mode.ioDisplayModeID,
            pointsWidth: mode.width,
            pointsHeight: mode.height,
            pixelWidth: mode.pixelWidth,
            pixelHeight: mode.pixelHeight,
            refreshRate: mode.refreshRate,
            isUsableForDesktopGUI: mode.isUsableForDesktopGUI()
        )
    }
}
