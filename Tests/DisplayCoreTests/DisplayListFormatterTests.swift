import DisplayCore
import Foundation
import Testing

@Test @MainActor func listsUniqueHiDPIScalesInOrderWithTheCurrentScaleMarked() throws {
    let provider: any DisplayProvider = FakeDisplayProvider()
    let displays = try provider.displays()

    #expect(DisplayListFormatter.text(displays) == """
    1 Odyssey G93SD (vendor 0x4c2d, product 0x773c, main: true) — looks like 3584x1008 (pixels 7168x2016) @ 120 Hz (scaled)
        2560x720
      * 3584x1008
        3840x1080

    2 Samsung Q80A (vendor 0x4c2d, product 0x1234, main: false) — looks like 3840x2160 (pixels 3840x2160) @ 59.94 Hz (native)
        1920x1080
    """)
}

@Test @MainActor func encodesDisplayAndModeKeysAndPreservesRefreshVariants() throws {
    let provider: any DisplayProvider = FakeDisplayProvider()
    let displays = try provider.displays()
    let data = try DisplayListFormatter.json(displays)
    let objects = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    #expect(objects.count == 2)
    let main = try #require(objects.first)
    #expect(Set(main.keys) == [
        "id", "name", "vendor", "product", "serial", "isMain", "isBuiltin", "currentMode", "modes", "nativePixelSize",
    ])
    #expect(main["vendor"] as? Int == 0x4c2d)
    #expect(main["product"] as? Int == 0x773c)
    #expect(main["serial"] as? Int == 1001)

    let currentMode = try #require(main["currentMode"] as? [String: Any])
    #expect(Set(currentMode.keys) == [
        "ioDisplayModeID", "pointsWidth", "pointsHeight", "pixelWidth", "pixelHeight", "refreshRate", "isHiDPI",
        "isUsableForDesktopGUI", "kind",
    ])
    #expect(currentMode["isHiDPI"] as? Bool == true)
    #expect(currentMode["isUsableForDesktopGUI"] as? Bool == true)
    #expect(currentMode["ioDisplayModeID"] as? Int == 11)
    #expect(currentMode["kind"] as? String == "scaled")
    let tvMode = try #require(objects.last?["currentMode"] as? [String: Any])
    #expect(tvMode["kind"] as? String == "native")

    let roundTrip = try JSONDecoder().decode([DisplayInfo].self, from: data)
    let odyssey = try #require(roundTrip.first)
    #expect(odyssey.currentMode?.refreshRate == 120)
    #expect(odyssey.currentMode?.ioDisplayModeID == 11)
    #expect(odyssey.serial == 1001)
    #expect(odyssey.nativePixelSize == PointsSize(width: 5120, height: 1440))
    #expect(odyssey.location == nil)
    let currentScaleModes = odyssey.modes.filter { $0.pointsWidth == 3584 }
    #expect(currentScaleModes.map(\.refreshRate).sorted() == [60, 120, 240])
    #expect(roundTrip.last?.currentMode?.isHiDPI == false)
    #expect(try DisplayListFormatter.json(roundTrip) == data)
}

@Test func displayLocationsRoundTripThroughListJSON() throws {
    let location = "IOService:/arm-io/dispext0@1000000"
    let display = ddcTestDisplay(serial: 1001, location: location, hasDuplicateIdentity: true)
    let data = try DisplayListFormatter.json([display])
    let decoded = try #require(JSONDecoder().decode([DisplayInfo].self, from: data).first)
    #expect(decoded.location == location)
    #expect(try DisplayListFormatter.json([decoded]) == data)
}

private struct FakeDisplayProvider: DisplayProvider {
    func displays() throws -> [DisplayInfo] {
        let odysseyCurrent = testMode(11, 3584, 1008, at: 120)
        let tvCurrent = testMode(21, 3840, 2160, at: 59.94, scale: 1)
        return [
            DisplayInfo(
                id: 1,
                name: "Odyssey G93SD",
                vendor: 0x4c2d,
                product: 0x773c,
                serial: 1001,
                isMain: true,
                isBuiltin: false,
                currentMode: odysseyCurrent,
                modes: [
                    testMode(12, 3840, 1080, at: 120),
                    testMode(13, 3584, 1008, at: 240),
                    testMode(14, 2560, 720, at: 60),
                    odysseyCurrent,
                    testMode(15, 3584, 1008, at: 60),
                    testMode(16, 5120, 1440, at: 120, scale: 1),
                ],
                nativePixelSize: PointsSize(width: 5120, height: 1440)
            ),
            DisplayInfo(
                id: 2,
                name: "Samsung Q80A",
                vendor: 0x4c2d,
                product: 0x1234,
                serial: 1002,
                isMain: false,
                isBuiltin: false,
                currentMode: tvCurrent,
                modes: [tvCurrent, testMode(22, 1920, 1080, at: 59.94)],
                nativePixelSize: PointsSize(width: 3840, height: 2160)
            ),
        ]
    }
}

func testMode(
    _ id: Int32, _ width: Int, _ height: Int, at refreshRate: Double = 60, scale: Int = 2, usable: Bool = true
) -> DisplayModeInfo {
    DisplayModeInfo(
        ioDisplayModeID: id,
        pointsWidth: width,
        pointsHeight: height,
        pixelWidth: width * scale,
        pixelHeight: height * scale,
        refreshRate: refreshRate,
        isUsableForDesktopGUI: usable
    )
}
