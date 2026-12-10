@testable import DisplayCore
import Foundation
import Testing

@Test func overrideEntriesRoundTripWithBigEndianWords() throws {
    let plain = OverrideEntry(width: 5120, height: 1440)
    let hiDPI = OverrideEntry(width: 5120, height: 1440, isHiDPI: true)
    let dimensions: [UInt8] = [0, 0, 0x14, 0, 0, 0, 0x05, 0xa0]
    let flags: [UInt8] = [0, 0, 0, 9, 0, 0x20, 0, 0]
    #expect(plain.data == Data(dimensions))
    #expect(hiDPI.data == Data(dimensions + flags))
    #expect(try OverrideEntry(data: plain.data) == plain)
    #expect(try OverrideEntry(data: hiDPI.data) == hiDPI)
}

@Test func overrideEntriesRejectUnsupportedSizesAndEitherWrongFlag() {
    for length in [0, 7, 9, 12, 15, 17, 20] {
        #expect(throws: OverrideFormatError.self) { try OverrideEntry(data: Data(repeating: 0, count: length)) }
    }
    for flagByte in [11, 13] {
        var data = OverrideEntry(width: 5120, height: 1440, isHiDPI: true).data
        data[flagByte] = 0
        #expect(throws: OverrideFormatError.self) { try OverrideEntry(data: data) }
    }
}

@Test func overridePlistRoundTripsAndUsesTheSystemPath() throws {
    let entry = OverrideEntry(width: 5120, height: 1440, isHiDPI: true)
    let value = DisplayOverride(vendor: 0x4c2d, product: 0x773c, entries: [entry])
    let xml = try value.propertyListData()
    let plist = try #require(PropertyListSerialization.propertyList(from: xml, format: nil) as? [String: Any])
    #expect(plist["DisplayVendorID"] as? Int == 0x4c2d)
    #expect(plist["DisplayProductID"] as? Int == 0x773c)
    #expect(plist["scale-resolutions"] as? [Data] == [entry.data])
    #expect(try DisplayOverride(propertyList: xml) == value)
    let binary = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
    #expect(try DisplayOverride(propertyList: binary) == value)
    #expect(overridePath(vendor: 0xa, product: 0xb0).path ==
            "/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-a/DisplayProductID-b0")
}

@Test func defaultOverridePlanFor5120By1440HasAllExpectedEntries() throws {
    let plan = try OverridePlan(nativeWidth: 5120, nativeHeight: 1440)
    #expect(plan.entries.count == 242)

    let belowNative = plan.entries.filter { $0.width < 5120 }
    #expect(belowNative.first == OverrideEntry(width: 2560, height: 720))
    #expect(belowNative.last == OverrideEntry(width: 5088, height: 1431))
    let expectedBelowNative = stride(from: 2560, through: 5088, by: 32).enumerated().map { index, width in
        OverrideEntry(width: UInt32(width), height: UInt32(720 + index * 9))
    }
    #expect(belowNative == expectedBelowNative)

    let pairedEntries = plan.entries.filter { $0.width >= 5120 }
    let expectedPairs = stride(from: 5120, through: 10240, by: 64).enumerated().flatMap { index, width in
        let height = UInt32(1440 + index * 18)
        return [OverrideEntry(width: UInt32(width), height: height),
                OverrideEntry(width: UInt32(width), height: height, isHiDPI: true)]
    }
    #expect(pairedEntries.count == expectedPairs.count)
    #expect(Set(pairedEntries) == Set(expectedPairs))
    #expect(pairedEntries.contains(OverrideEntry(width: 5120, height: 1440)))
    #expect(pairedEntries.contains(OverrideEntry(width: 7168, height: 2016, isHiDPI: true)))
    #expect(pairedEntries.contains(OverrideEntry(width: 10240, height: 2880, isHiDPI: true)))
}

private struct DefaultPlanPanel: Sendable {
    let width: UInt32
    let height: UInt32
    let hiDPIWidth: UInt32
    let hiDPIHeight: UInt32

    init(_ width: UInt32, _ height: UInt32, hiDPIWidth: UInt32, hiDPIHeight: UInt32) {
        self.width = width
        self.height = height
        self.hiDPIWidth = hiDPIWidth
        self.hiDPIHeight = hiDPIHeight
    }
}

@Test(arguments: [
    DefaultPlanPanel(1920, 1080, hiDPIWidth: 2560, hiDPIHeight: 1440), // Looks like 1280x720.
    DefaultPlanPanel(2560, 1440, hiDPIWidth: 3840, hiDPIHeight: 2160), // Looks like 1920x1080.
    DefaultPlanPanel(3440, 1440, hiDPIWidth: 5104, hiDPIHeight: 2137), // Closest to a 2560-wide logical size.
    DefaultPlanPanel(3840, 2160, hiDPIWidth: 5120, hiDPIHeight: 2880), // Looks like 2560x1440.
    DefaultPlanPanel(5120, 1440, hiDPIWidth: 7168, hiDPIHeight: 2016), // Looks like 3584x1008.
])
private func defaultOverridePlanFitsCommonPanel(_ panel: DefaultPlanPanel) throws {
    let plan = try OverridePlan(nativeWidth: panel.width, nativeHeight: panel.height)
    let widthRange = (panel.width / 2)...(panel.width * 2)
    for entry in plan.entries {
        #expect(widthRange.contains(entry.width))
        let scaledHeight = Double(entry.width) * Double(panel.height) / Double(panel.width)
        #expect(entry.height == UInt32(scaledHeight.rounded(.toNearestOrAwayFromZero)))
    }

    let entries = Set(plan.entries)
    #expect(entries.count == plan.entries.count)
    #expect(entries.contains(OverrideEntry(width: panel.width, height: panel.height)))
    #expect(entries.contains(OverrideEntry(width: panel.width, height: panel.height, isHiDPI: true)))
    #expect(entries.contains(OverrideEntry(width: panel.hiDPIWidth, height: panel.hiDPIHeight, isHiDPI: true)))
}

@Test func customPlanHonorsBothStepsAndRoundsFractionalHeights() throws {
    let plan = try OverridePlan(nativeWidth: 5120, nativeHeight: 1440, minWidth: 2559, plainStep: 4,
                                hiDPIFrom: 2568, hiDPIStep: 8, maxWidth: 2580)
    #expect(plan.entries.map(\.width) == [2559, 2563, 2567, 2568, 2568, 2576, 2576])
    #expect(plan.entries.map(\.height) == [720, 721, 722, 722, 722, 725, 725])
    #expect(plan.entries.map(\.isHiDPI) == [false, false, false, false, true, false, true])
    let hiDPIOnlyRange = try OverridePlan(nativeWidth: 5120, nativeHeight: 1440, minWidth: 5200, maxWidth: 5200)
    #expect(hiDPIOnlyRange.entries.map(\.isHiDPI) == [false, true])
}

@Test func invalidOverridePlansFailBeforeGeneratingEntries() {
    #expect(throws: OverridePlanError.invalidNativeSize) { try OverridePlan(nativeWidth: 0, nativeHeight: 1440) }
    #expect(throws: OverridePlanError.invalidParameters) {
        try OverridePlan(nativeWidth: 5120, nativeHeight: 1440, minWidth: 20, maxWidth: 19)
    }
    #expect(throws: OverridePlanError.invalidParameters) {
        try OverridePlan(nativeWidth: 5120, nativeHeight: 1440, plainStep: 0)
    }
    #expect(throws: OverridePlanError.tooManyEntries) {
        try OverridePlan(nativeWidth: 5120, nativeHeight: 1440, hiDPIStep: 1, maxWidth: UInt32.max)
    }
}

@Test func overrideDiffIgnoresOrderingAndDuplicatesButDistinguishesFlags() {
    let plain = OverrideEntry(width: 5120, height: 1440)
    let hiDPI = OverrideEntry(width: 5120, height: 1440, isHiDPI: true)
    let bigger = OverrideEntry(width: 5184, height: 1458)
    let smaller = OverrideEntry(width: 2560, height: 720)
    let diff = OverrideDiff(installed: [bigger, plain, plain], proposed: [hiDPI, smaller, bigger])
    #expect(diff.added == [smaller, hiDPI])
    #expect(diff.removed == [plain])
    #expect(OverrideDiff(installed: [hiDPI, plain], proposed: [plain, hiDPI, plain]).isEmpty)
}
