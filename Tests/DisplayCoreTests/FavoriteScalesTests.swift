@testable import aqp_display
@testable import DisplayCore
import Foundation
import Testing

@Test func missingFavoritesFileIsEmpty() throws {
    try withFavoriteTestDirectory { directory in
        let url = directory.appending(path: "favorites.json")
        let favorites = FavoriteScales(url: url)
        let display = testDisplay()
        let size = PointsSize(width: 1920, height: 1080)

        let stored = try favorites.favorites(for: display)
        let isFavorite = try favorites.isFavorite(size, for: display)
        #expect(stored.isEmpty)
        #expect(!isFavorite)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
}

@Test func favoriteScalesPersistInOrderAndStaySeparateByDisplay() throws {
    try withFavoriteTestDirectory { directory in
        let url = directory.appending(path: "favorites.json")
        let favorites = FavoriteScales(url: url)
        let display = testDisplay(id: 10, serial: 100)
        let reconnected = testDisplay(id: 11, serial: 100)
        let other = testDisplay(id: 20, serial: 101)
        let narrow = PointsSize(width: 1280, height: 720)
        let short = PointsSize(width: 1920, height: 1080)
        let tall = PointsSize(width: 1920, height: 1200)

        try favorites.add(tall, for: display)
        try favorites.add(short, for: display)
        try favorites.add(short, for: display)
        try favorites.add(narrow, for: display)
        try favorites.add(tall, for: other)

        let reopened = FavoriteScales(url: url)
        #expect(try reopened.favorites(for: reconnected) == [narrow, short, tall])
        #expect(try reopened.favorites(for: other) == [tall])
        #expect(try reopened.isFavorite(short, for: reconnected))

        try reopened.remove(short, for: reconnected)
        try reopened.remove(short, for: reconnected)
        try reopened.toggle(tall, for: reconnected)
        #expect(try favorites.favorites(for: display) == [narrow])
        #expect(try !favorites.isFavorite(tall, for: display))
        try reopened.toggle(tall, for: reconnected)
        #expect(try favorites.favorites(for: display) == [narrow, tall])
        #expect(try favorites.favorites(for: other) == [tall])
    }
}

@Test func legacyScaleAndFavoritesStillLoadForADisplayWithAUniqueSerial() throws {
    try withFavoriteTestDirectory { directory in
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let preferencesURL = directory.appending(path: "preferences.json")
        let favoritesURL = directory.appending(path: "favorites.json")
        try Data(#"{"19501-30524-12345678":{"width":1920,"height":1080}}"#.utf8).write(to: preferencesURL)
        try Data(#"{"19501-30524-12345678":[{"width":1280,"height":720}]}"#.utf8).write(to: favoritesURL)
        let display = ddcTestDisplay(serial: 12345678, location: "IOService:/arm-io/dispext0@1000000")

        #expect(try ScalePreferences(url: preferencesURL).savedScale(for: display) == PointsSize(width: 1920, height: 1080))
        #expect(try ScalePreferences(url: preferencesURL).savedSelection(for: display)?.isHiDPI == nil)
        #expect(try FavoriteScales(url: favoritesURL).favorites(for: display) == [PointsSize(width: 1280, height: 720)])
    }
}

@Test func favoritesKeepVariantsSeparateAndLegacyReadersKeepOtherDisplays() throws {
    try withFavoriteTestDirectory { directory in
        let low = testMode(1, 1080, 1920, scale: 1)
        let sharp = testMode(2, 1080, 1920)
        let display = testDisplay(modes: [low, sharp])
        let other = testDisplay(serial: 2)
        let url = directory.appending(path: "favorites.json")
        let favorites = FavoriteScales(url: url)

        try favorites.add(sharp.pointsSize, for: display)
        try favorites.add(sharp.pointsSize, for: other)
        #expect(try favorites.favoriteSelections(for: display) == [sharp.scaleSelection])
        try favorites.toggle(low.scaleSelection, for: display)
        let reopened = FavoriteScales(url: url)
        #expect(try reopened.favoriteSelections(for: display) == [sharp.scaleSelection, low.scaleSelection])

        let oldReader = ScaleFile<Set<PointsSize>>(url: url)
        #expect(try oldReader.load() == [display.preferenceKey: [low.pointsSize], other.preferenceKey: [sharp.pointsSize]])
        try reopened.toggle(sharp.scaleSelection, for: display)
        #expect(try reopened.favoriteSelections(for: display) == [low.scaleSelection])
        #expect(scaleOptions(for: display).allSatisfy { $0.selection != low.scaleSelection })
        #expect(low.scaleSelection.option(for: display)?.modes.map(\.ioDisplayModeID) == [1])
        try reopened.toggle(low.scaleSelection, for: display)
        #expect(try reopened.favoriteSelections(for: display).isEmpty)
    }
}

@Test func newPreferencesCanBeReadByTheSizeOnlyDecoder() throws {
    try withFavoriteTestDirectory { directory in
        let url = directory.appending(path: "preferences.json")
        let display = testDisplay()
        let other = testDisplay(serial: 2)
        let low = testMode(1, 1080, 1920, scale: 1)
        let preferences = ScalePreferences(url: url)
        try preferences.save(low.pointsSize, for: other)
        try preferences.save(low.scaleSelection, for: display, applying: {})

        let legacy = try ScaleFile<PointsSize>(url: url).load()
        #expect(legacy == [display.preferenceKey: low.pointsSize, other.preferenceKey: low.pointsSize])
    }
}

@Test func aLoneDisplayWithoutSerialKeepsItsKeyOnAnyPort() {
    let first = ddcTestDisplay(serial: 0, location: "IOService:/arm-io/dispext0@1000000")
    let moved = ddcTestDisplay(serial: 0, location: "IOService:/arm-io/dispext1@2000000")
    #expect(first.preferenceKey == "19501-30524-0")
    #expect(moved.preferenceKey == first.preferenceKey)
}

@Test(arguments: [0, 12345678] as [UInt32])
func identicalDisplaysPersistDifferentScalesAndFavorites(serial: UInt32) throws {
    try withFavoriteTestDirectory { directory in
        let preferences = ScalePreferences(url: directory.appending(path: "preferences.json"))
        let favorites = FavoriteScales(url: directory.appending(path: "favorites.json"))
        let firstLocation = "IOService:/arm-io/dispext0@1000000"
        let first = ddcTestDisplay(id: 1, serial: serial, location: firstLocation, hasDuplicateIdentity: true)
        let second = ddcTestDisplay(id: 2, serial: serial, location: "IOService:/arm-io/dispext1@2000000",
                                    hasDuplicateIdentity: true)
        let firstSize = PointsSize(width: 1920, height: 1080)
        let secondSize = PointsSize(width: 1280, height: 720)

        try preferences.save(firstSize, for: first)
        try preferences.save(secondSize, for: second)
        try favorites.add(firstSize, for: first)
        try favorites.add(secondSize, for: second)

        let reconnected = ddcTestDisplay(id: 3, serial: serial, location: firstLocation, hasDuplicateIdentity: true)
        #expect(try preferences.savedScale(for: reconnected) == firstSize)
        #expect(try favorites.favorites(for: reconnected) == [firstSize])
        #expect(try preferences.savedScale(for: second) == secondSize)
        #expect(try favorites.favorites(for: second) == [secondSize])
    }
}

@Test func changingFavoritesLeavesScalePreferencesUntouched() throws {
    try withFavoriteTestDirectory { directory in
        let preferencesURL = directory.appending(path: "preferences.json")
        let preferences = ScalePreferences(url: preferencesURL)
        let favorites = FavoriteScales(url: directory.appending(path: "favorites.json"))
        let display = testDisplay()
        let saved = PointsSize(width: 1920, height: 1080)
        let favorite = PointsSize(width: 1280, height: 720)
        try preferences.save(saved, for: display)
        let original = try Data(contentsOf: preferencesURL)

        try favorites.add(favorite, for: display)
        try favorites.remove(favorite, for: display)
        try favorites.toggle(saved, for: display)

        #expect(try Data(contentsOf: preferencesURL) == original)
        #expect(try preferences.savedScale(for: display) == saved)
    }
}

@Test @MainActor func favoriteCLIParsesSelectorsAndOnlyAddsOfferedScales() throws {
    try withFavoriteTestDirectory { directory in
        let current = testMode(1, 1920, 1080)
        let smaller = testMode(2, 1280, 720)
        let display = testDisplay(id: 10, isMain: true, current: current, modes: [current, smaller])
        let store = FavoriteScales(url: directory.appending(path: "favorites.json"))
        var output: [String] = []

        @MainActor func run(_ arguments: String...) throws {
            try runFavorites(arguments, displays: { [display] }, favorites: store, writeLine: { output.append($0) })
        }

        try run("favorite", "add", "oDySsEy", "1920X1080")
        try run("favorite", "add", "10", "1280")
        #expect(throws: UsageError.self) { try run("favorite", "add", "main", "1920x1200") }
        try run("favorites", "main")
        #expect(output == ["  1280x720", "* 1920x1080"])
    }
}

@Test @MainActor func favoriteCLIRemovesUnavailableScalesAndRequiresAnUnambiguousWidth() throws {
    try withFavoriteTestDirectory { directory in
        let display = testDisplay(isMain: true)
        let store = FavoriteScales(url: directory.appending(path: "favorites.json"))
        let short = PointsSize(width: 1920, height: 1080)
        let tall = PointsSize(width: 1920, height: 1200)
        try store.add(short, for: display)
        try store.add(tall, for: display)
        var output: [String] = []

        @MainActor func run(_ arguments: String...) throws {
            try runFavorites(arguments, displays: { [display] }, favorites: store, writeLine: { output.append($0) })
        }

        try run("favorites", "main")
        #expect(output == ["  1920x1080", "  1920x1200"])
        #expect(throws: UsageError.self) { try run("favorite", "remove", "main", "1920") }
        #expect(try store.favorites(for: display) == [short, tall])
        try run("favorite", "remove", "main", "1920x1200")
        try run("favorite", "remove", "main", "1920")
        #expect(try store.favorites(for: display).isEmpty)
    }
}

@Test @MainActor func favoriteCLIRejectsInvalidArgumentsBeforeReadingDisplays() {
    withFavoriteTestDirectory { directory in
        let store = FavoriteScales(url: directory.appending(path: "favorites.json"))
        for arguments in [
            ["favorites"],
            ["favorites", "main", "--json"],
            ["favorite", "toggle", "main", "1920"],
            ["favorite", "add", "main"],
            ["favorite", "add", "main", "1920x"],
            ["favorite", "remove", "main", "0"],
            ["favorite", "remove", "main", "1920", "--yes"],
        ] {
            #expect(throws: UsageError.self) {
                try runFavorites(arguments, displays: {
                    Issue.record("Invalid arguments queried displays.")
                    return []
                }, favorites: store, writeLine: { _ in })
            }
        }
    }
}

private func withFavoriteTestDirectory(_ action: (URL) throws -> Void) rethrows {
    let temporaryDirectory = ProcessInfo.processInfo.environment["TMPDIR"]
        .map { URL(filePath: $0, directoryHint: .isDirectory) } ?? FileManager.default.temporaryDirectory
    let directory = temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try action(directory)
}
