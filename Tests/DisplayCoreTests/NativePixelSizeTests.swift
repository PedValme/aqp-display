@testable import DisplayCore
import Testing

@Test func nativePixelSizeMatchesMeasured5120x1440Modes() {
    let modes = [
        nativeSizeMode(5120, 1440, points: (2560, 720), isNative: true),
        nativeSizeMode(5120, 1440, isNative: true),
        nativeSizeMode(7168, 2016, points: (3584, 1008)),
        nativeSizeMode(3840, 1080),
    ]
    #expect(detectNativePixelSize(from: modes) == PointsSize(width: 5120, height: 1440))
}

@Test func nativePixelSizeMatchesMeasured3840x2160Modes() {
    let modes = [
        nativeSizeMode(3840, 2160, points: (1920, 1080), isNative: true),
        nativeSizeMode(3840, 2160, isNative: true),
        nativeSizeMode(5120, 2880, points: (2560, 1440)),
        nativeSizeMode(2560, 1440),
    ]
    #expect(detectNativePixelSize(from: modes) == PointsSize(width: 3840, height: 2160))
}

@Test func nativeFlagTakesPriorityOverLargerOneToOneMode() {
    let modes = [
        nativeSizeMode(1920, 1080, points: (960, 540), isNative: true),
        nativeSizeMode(2560, 1440),
    ]
    #expect(detectNativePixelSize(from: modes) == PointsSize(width: 1920, height: 1080))
}

@Test func nativePixelSizeFallsBackToLargestOneToOnePixelAreaWithoutNativeFlags() {
    let modes = [
        nativeSizeMode(5120, 1440),
        nativeSizeMode(3840, 2160),
        nativeSizeMode(5120, 2880, points: (5120, 1440)),
        nativeSizeMode(7680, 4320, points: (3840, 2160)),
    ]
    #expect(detectNativePixelSize(from: modes) == PointsSize(width: 3840, height: 2160))
}

@Test func nativePixelSizeFallsBackWhenNativeFlagsDisagree() {
    let modes = [
        nativeSizeMode(5120, 1440, points: (2560, 720), isNative: true),
        nativeSizeMode(3840, 2160, points: (1920, 1080), isNative: true),
        nativeSizeMode(2560, 1440),
        nativeSizeMode(1920, 1080),
    ]
    #expect(detectNativePixelSize(from: modes) == PointsSize(width: 2560, height: 1440))
}

@Test func nativePixelSizeIsUnavailableWithoutNativeOrOneToOneModes() {
    #expect(detectNativePixelSize(from: []) == nil)
    #expect(detectNativePixelSize(from: [nativeSizeMode(3840, 2160, points: (1920, 1080))]) == nil)
}

@Test(arguments: [(0.0, false), (90.0, true), (180.0, false), (270.0, true), (-90.0, true), (360.0, false)])
func overridePanelSizeIgnoresTheCurrentRotation(rotation: Double, isQuarterTurn: Bool) {
    let panel = PointsSize(width: 2560, height: 1440)
    let reported = isQuarterTurn ? PointsSize(width: 1440, height: 2560) : panel
    #expect(unrotatedPanelSize(reported, rotation: rotation) == panel)
}

private func nativeSizeMode(
    _ width: Int, _ height: Int, points: (width: Int, height: Int)? = nil, isNative: Bool = false
) -> NativeSizeMode {
    NativeSizeMode(pixelSize: PointsSize(width: width, height: height),
                   pointsSize: PointsSize(width: points?.width ?? width, height: points?.height ?? height),
                   isNative: isNative)
}
