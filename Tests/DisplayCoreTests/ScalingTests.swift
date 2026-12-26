@testable import aqp_display
import CoreGraphics
import DisplayCore
import Foundation
import Testing

@Test func filtersOdysseyScalesAndGroupsRefreshVariants() throws {
    let display = testDisplay(modes: [
        testMode(1, 3840, 1080, at: 120),
        testMode(2, 3584, 1008, at: 120),
        testMode(3, 400, 300),
        testMode(4, 3584, 1008, at: 60),
        testMode(5, 2560, 720),
        testMode(6, 5120, 1440, scale: 1),
        testMode(7, 3200, 900, usable: false),
        testMode(8, 2560, 720, scale: 1),
        testMode(9, 4480, 1260, scale: 1),
    ], nativePixelSize: PointsSize(width: 5120, height: 1440))

    // 1x modes only above the widest HiDPI scale, so the list reaches native (100 %); 2560x720 stays HiDPI-only.
    let options = scaleOptions(for: display)
    #expect(options.map(\.label) == ["2560x720", "3584x1008", "3840x1080", "4480x1260 · 1x", "5120x1440 · 1x"])
    #expect(options.map { $0.kind(current: display.currentMode) } == [.native, .scaled, .scaled, .scaled, .native])
    #expect(options.first?.modes.map(\.ioDisplayModeID) == [5])
    let currentScale = try #require(options.first { $0.pointsWidth == 3584 })
    #expect(currentScale.modes.map(\.ioDisplayModeID) == [2, 4])
}

@Test func showing1xAddsRowsBesideHiDPIAndMarksOnlyTheCurrentVariant() {
    let sharp = testMode(1, 1080, 1920)
    let low = testMode(2, 1080, 1920, scale: 1)
    let native = testMode(3, 1440, 2560, scale: 1)
    let otherRatio = testMode(4, 1024, 1280, scale: 1)
    let unusable = testMode(5, 900, 1600, scale: 1, usable: false)
    let display = testDisplay(current: low, modes: [sharp, low, native, otherRatio, unusable])

    let hidden = scaleOptions(for: display)
    #expect(hidden.map(\.label) == ["1080x1920", "1440x2560 · 1x"])
    #expect(hidden.filter { $0.selection.matches(display.currentMode) }.isEmpty)

    let shown = scaleOptions(for: display, show1xSizes: true)
    // A 1x mode of another aspect ratio would stretch or letterbox the picture, so it stays out.
    #expect(shown.map(\.label) == ["1080x1920", "1080x1920 · 1x", "1440x2560 · 1x"])
    #expect(shown.filter { $0.selection.matches(display.currentMode) }.map(\.label) == ["1080x1920 · 1x"])
}

@Test func choosing1xSavesAndReappliesTheVariantAcrossDisplayIDs() throws {
    try withPreferences { preferences in
        let sharp = testMode(1, 1080, 1920)
        let low = testMode(2, 1080, 1920, scale: 1)
        let modes = [sharp, low]
        let connected = testDisplay(id: 1, current: sharp, modes: modes)
        let reconnected = testDisplay(id: 2, current: sharp, modes: modes)
        let other = testDisplay(id: 3, serial: 2)
        let otherSize = PointsSize(width: 1920, height: 1080)
        let switcher = FakeModeSwitcher()
        let row = try #require(scaleOptions(for: connected, show1xSizes: true).first { !$0.isHiDPI })

        try preferences.save(otherSize, for: other)
        try applyScale(bestMode(for: row, current: connected.currentMode), to: connected,
                       preferences: preferences, switcher: switcher)
        #expect(try preferences.savedSelection(for: reconnected) == row.selection)
        #expect(try preferences.savedScale(for: other) == otherSize)

        _ = reapply(displays: [reconnected], preferences: preferences, switcher: switcher)
        _ = reapply(displays: [testDisplay(id: 2, current: low, modes: modes)],
                    preferences: preferences, switcher: switcher)
        #expect(switcher.calls == [.init(display: 1, modeID: 2), .init(display: 2, modeID: 2)])

        try applyScale(sharp, to: connected, preferences: preferences, switcher: switcher)
        _ = reapply(displays: [testDisplay(id: 2, current: low, modes: modes)],
                    preferences: preferences, switcher: switcher)
        #expect(switcher.calls.suffix(2) == [.init(display: 1, modeID: 1), .init(display: 2, modeID: 1)])
    }
}

@Test func classifiesTheCurrentModeAndTheModeEachOptionWouldApply() throws {
    let nativePixelSize = PointsSize(width: 3840, height: 2160)
    let native = testMode(1, 1920, 1080, at: 60)
    let scaled = testMode(2, 1920, 1080, at: 120, scale: 3)
    let sameRate = testMode(3, 1920, 1080, at: 60, scale: 3)
    let tv = testDisplay(name: "Q80A", current: native, modes: [native, scaled], nativePixelSize: nativePixelSize)
    let option = try #require(scaleOptions(for: tv).first)

    #expect(tv.currentScaleKind == .native)
    #expect(option.kind(current: tv.currentMode) == .native)
    #expect(option.kind(current: scaled) == .scaled)

    let withSameRate = testDisplay(current: native, modes: [native, sameRate], nativePixelSize: nativePixelSize)
    let sameRateOption = try #require(scaleOptions(for: withSameRate).first)
    #expect(withSameRate.currentScaleKind == .native)
    #expect(sameRateOption.kind(current: withSameRate.currentMode) == .scaled)

    let unknown = testDisplay(current: native, modes: [native])
    #expect(unknown.currentScaleKind == nil)
    #expect(try #require(scaleOptions(for: unknown).first).kind(current: native) == nil)
}

@Test func scalesCLIIncludesKindInTextAndJSON() throws {
    let current = testMode(2, 3584, 1008)
    let display = testDisplay(current: current, modes: [
        testMode(1, 2560, 720), current, testMode(3, 4480, 1260, scale: 1), testMode(4, 5120, 1440, scale: 1),
    ], nativePixelSize: PointsSize(width: 5120, height: 1440))

    #expect(try scalesOutput(for: display, json: false) == """
      2560x720 (native)
    * 3584x1008 (scaled)
      4480x1260 (scaled)
      5120x1440 (native)
    """)

    let json = try scalesOutput(for: display, json: true)
    let entries = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]])
    #expect(entries.map { $0["kind"] as? String } == ["native", "scaled", "scaled", "native"])
    #expect(entries.map { $0["isCurrent"] as? Bool } == [false, true, false, false])
}

@Test func fallsBackToUsableLowResolutionModesWithTheNativeRatio() {
    let display = testDisplay(modes: [
        testMode(1, 4096, 2304, scale: 1),
        testMode(2, 400, 300),
        testMode(3, 1616, 900, scale: 1),
        testMode(4, 1617, 900, scale: 1),
        testMode(5, 1920, 1080, scale: 1, usable: false),
    ])

    #expect(scaleOptions(for: display).map(\.size.description) == ["1616x900", "4096x2304"])
    #expect(scaleOptions(for: testDisplay()).isEmpty)
}

@Test func prefersTheCurrentRefreshRateThenTheHighestRateAndPixelSize() throws {
    let display = testDisplay(modes: [
        testMode(1, 1920, 1080, at: 60),
        testMode(2, 1920, 1080, at: 120, scale: 3),
        testMode(3, 1920, 1080, at: 60, scale: 3),
        testMode(4, 1920, 1080, at: 120),
    ])
    let option = try #require(scaleOptions(for: display).first)

    #expect(bestMode(for: option, current: testMode(5, 1280, 720)).ioDisplayModeID == 3)
    #expect(bestMode(for: option, current: testMode(6, 1280, 720, at: 59.94)).ioDisplayModeID == 2)
    #expect(bestMode(for: option, current: nil).ioDisplayModeID == 2)
}

@Test func selectsDisplaysByIDMainAndCaseInsensitiveName() throws {
    let displays = [
        testDisplay(id: 10, name: "Samsung Odyssey", isMain: true),
        testDisplay(id: 20, name: "Samsung Q80A"),
    ]

    #expect(try selectDisplay("20", from: displays).id == 20)
    #expect(try selectDisplay("main", from: displays).id == 10)
    #expect(try selectDisplay("oDySsEy", from: displays).id == 10)
    #expect(throws: DisplaySelectionError.self) { try selectDisplay("samsung", from: displays) }
    #expect(throws: DisplaySelectionError.self) { try selectDisplay("missing", from: displays) }

    do {
        _ = try selectDisplay("samsung", from: displays)
    } catch let error as DisplaySelectionError {
        #expect(error.message.contains("10 Samsung Odyssey"))
        #expect(error.message.contains("20 Samsung Q80A"))
    }
}

@Test func preferencesRoundTripAcrossDisplayIDChangesAndKeepDifferentSerials() throws {
    try withPreferences { preferences in
        let first = testDisplay(id: 10, serial: 100)
        let second = testDisplay(id: 20, serial: 101)
        let reconnected = testDisplay(id: 12, serial: 100)
        let firstSize = PointsSize(width: 1920, height: 1080)
        let secondSize = PointsSize(width: 3840, height: 2160)

        #expect(try preferences.savedScale(for: first) == nil)
        try preferences.save(firstSize, for: first)
        try preferences.save(secondSize, for: second)
        #expect(try preferences.savedScale(for: reconnected) == firstSize)
        #expect(try preferences.savedScale(for: second) == secondSize)
    }
}

@Test func reapplyOnlySwitchesDisplaysWithAnAvailableDifferentSavedScale() throws {
    try withPreferences { preferences in
        let current = testMode(11, 2560, 720, at: 120)
        let target = testMode(12, 3584, 1008, at: 120)
        let fastest = testMode(13, 3584, 1008, at: 240)
        let modes = [current, target, fastest]
        let needsSwitch = testDisplay(id: 1, serial: 1, current: current, modes: modes)
        let alreadySet = testDisplay(id: 2, serial: 2, current: fastest, modes: modes)
        let unavailable = testDisplay(id: 3, serial: 3, current: current, modes: modes)
        let noPreference = testDisplay(id: 4, serial: 4, current: current, modes: modes)
        let displays = [needsSwitch, alreadySet, unavailable, noPreference]
        let switcher = FakeModeSwitcher()

        try preferences.save(target.pointsSize, for: needsSwitch)
        try preferences.save(target.pointsSize, for: alreadySet)
        try preferences.save(PointsSize(width: 3840, height: 1080), for: unavailable)

        let preview = reapply(displays: displays, preferences: preferences, switcher: switcher, dryRun: true)
        #expect(switcher.calls.isEmpty)
        #expect(preview.lines.first?.contains("would switch") == true)
        #expect(!preview.hadErrors)

        let lines = reapply(displays: displays, preferences: preferences, switcher: switcher)
        #expect(switcher.calls == [.init(display: 1, modeID: 12)])
        try #require(lines.count == 4)
        #expect(lines[0].contains("switched"))
        #expect(lines[1].contains("already at"))
        #expect(lines[2].contains("is unavailable"))
        #expect(lines[3].contains("no saved scale"))
    }
}

@Test(arguments: [false, true])
func reapplyStaysLimitedUntilSixtySecondsAfterTheLastNeededSwitch(fails: Bool) throws {
    try withPreferences { preferences in
        let current = testMode(11, 2560, 720)
        let target = testMode(12, 3584, 1008)
        let display = testDisplay(current: current, modes: [current, target])
        let switcher = FakeModeSwitcher(fails: fails)
        var now = ContinuousClock().now
        let limiter = ScaleReapplyLimiter(now: { now })
        try preferences.save(target.pointsSize, for: display)

        func run() -> ReapplyReport {
            reapply(displays: [display], preferences: preferences, switcher: switcher, dryRun: false, limiter: limiter)
        }

        for _ in 0..<3 {
            #expect(run().hadErrors == fails)
            now += .seconds(2)
        }
        #expect(switcher.calls == Array(repeating: .init(display: 1, modeID: 12), count: 3))

        // The fourth attempt and every event in the next 62 seconds must be held back.
        for event in 0...31 {
            if event > 0 { now += .seconds(2) }
            let report = run()
            #expect(report.hadErrors)
            #expect(report.lines == [
                "1 Odyssey: keeps leaving its saved scale 3584x1008, so it was not applied again. Choose a scale to retry.",
            ])
            #expect(switcher.calls.count == 3)
        }

        now += .seconds(60)
        #expect(run().hadErrors == fails)
        #expect(switcher.calls.count == 4)
    }
}

@Test func reapplyLimitSurvivesReconnectAndClearsForTheDisplayChosenInTheMenu() throws {
    try withPreferences { preferences in
        let current = testMode(11, 2560, 720)
        let target = testMode(12, 3584, 1008)
        let modes = [current, target]
        let first = testDisplay(id: 1, serial: 1, current: current, modes: modes)
        let other = testDisplay(id: 2, serial: 2, current: current, modes: modes)
        let atSavedScale = testDisplay(id: 1, serial: 1, current: target, modes: modes)
        let reconnected = testDisplay(id: 3, serial: 1, current: current, modes: modes)
        let switcher = FakeModeSwitcher()
        let now = ContinuousClock().now
        let limiter = ScaleReapplyLimiter(now: { now })
        try preferences.save(target.pointsSize, for: first)
        try preferences.save(target.pointsSize, for: other)

        func run(_ displays: [DisplayInfo]) -> ReapplyReport {
            reapply(displays: displays, preferences: preferences, switcher: switcher, dryRun: false, limiter: limiter)
        }

        for _ in 0..<3 {
            #expect(!run([first]).hadErrors)
        }
        #expect(!run([atSavedScale]).hadErrors)
        #expect(!run([]).hadErrors)
        #expect(run([reconnected, other]).hadErrors)
        #expect(switcher.calls.map(\.display) == [1, 1, 1, 2])

        for _ in 0..<2 {
            #expect(!run([other]).hadErrors)
        }
        limiter.reset(for: reconnected)
        try applyScale(target, to: reconnected, preferences: preferences, switcher: switcher)

        // The selected scale reverted again. Only the display the user chose can retry.
        #expect(!run([reconnected]).hadErrors)
        #expect(run([other]).hadErrors)
        #expect(switcher.calls.map(\.display) == [1, 1, 1, 2, 2, 2, 3, 3])
    }
}

@Test func unlimitedReapplyAndDryRunsDoNotUseTheLimit() throws {
    try withPreferences { preferences in
        let current = testMode(11, 2560, 720)
        let target = testMode(12, 3584, 1008)
        let display = testDisplay(current: current, modes: [current, target])
        let switcher = FakeModeSwitcher()
        var now = ContinuousClock().now
        let limiter = ScaleReapplyLimiter(now: { now })
        try preferences.save(target.pointsSize, for: display)

        func run(dryRun: Bool = false) -> ReapplyReport {
            reapply(displays: [display], preferences: preferences, switcher: switcher, dryRun: dryRun, limiter: limiter)
        }

        for _ in 0..<4 {
            let report = reapply(displays: [display], preferences: preferences, switcher: switcher, dryRun: false)
            #expect(!report.hadErrors)
            #expect(report.lines.first?.contains("switched") == true)
        }
        #expect(switcher.calls.count == 4)

        #expect(!run(dryRun: true).hadErrors)
        for _ in 0..<3 {
            #expect(!run().hadErrors)
        }
        #expect(run().hadErrors)
        #expect(switcher.calls.count == 7)

        now += .seconds(59)
        let preview = run(dryRun: true)
        #expect(!preview.hadErrors)
        #expect(preview.lines.first?.contains("would switch") == true)
        #expect(switcher.calls.count == 7)

        now += .seconds(1)
        #expect(!run().hadErrors)
        #expect(switcher.calls.count == 8)
    }
}

@Test func aFailedSwitchKeepsThePreviousPreference() throws {
    try withPreferences { preferences in
        let display = testDisplay()
        let previous = PointsSize(width: 2560, height: 720)
        try preferences.save(previous, for: display)

        #expect(throws: SwitchFailure.self) {
            try applyScale(testMode(12, 3584, 1008), to: display,
                           preferences: preferences, switcher: FakeModeSwitcher(fails: true))
        }
        #expect(try preferences.savedScale(for: display) == previous)
    }
}

func testDisplay(
    id: CGDirectDisplayID = 1, serial: UInt32 = 1, name: String = "Odyssey", isMain: Bool = false,
    current: DisplayModeInfo? = nil, modes: [DisplayModeInfo] = [], nativePixelSize: PointsSize? = nil
) -> DisplayInfo {
    DisplayInfo(id: id, name: name, vendor: 0x4c2d, product: 0x773c, serial: serial,
                isMain: isMain, isBuiltin: false, currentMode: current, modes: modes, nativePixelSize: nativePixelSize)
}

private func withPreferences(_ test: (ScalePreferences) throws -> Void) throws {
    let temporaryDirectory = ProcessInfo.processInfo.environment["TMPDIR"]
        .map { URL(filePath: $0, directoryHint: .isDirectory) } ?? FileManager.default.temporaryDirectory
    let directory = temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try test(ScalePreferences(url: directory.appending(path: "preferences.json")))
}

private final class FakeModeSwitcher: ModeSwitcher {
    struct Call: Equatable {
        let display: CGDirectDisplayID
        let modeID: Int32
    }

    private(set) var calls: [Call] = []
    private let fails: Bool

    init(fails: Bool = false) { self.fails = fails }

    func setMode(display: CGDirectDisplayID, modeID: Int32) throws {
        calls.append(Call(display: display, modeID: modeID))
        if fails { throw SwitchFailure() }
    }
}

private struct SwitchFailure: Error {}
