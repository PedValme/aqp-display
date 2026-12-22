import Foundation

public struct BrightnessPreferences: Sendable {
    public static var defaultURL: URL {
        URL.applicationSupportDirectory.appending(path: "aqp-display/brightness.json")
    }

    private let url: URL
    private var file: ScaleFile<Double> { ScaleFile(url: url) }

    public init(url: URL = Self.defaultURL) {
        self.url = url
    }

    public func savedPercent(for display: DisplayInfo) throws -> Double? {
        try file.load()[display.preferenceKey]
    }

    func save(_ percent: Double, for display: DisplayInfo) throws {
        try file.withLock(creating: true) {
            var entries = try file.load()
            entries[display.preferenceKey] = percent
            try file.replace(entries)
        }
    }

    func adopt(_ percent: Double, for display: DisplayInfo) throws {
        let key = display.preferenceKey
        guard let previous = try file.load()[key], previous != percent else { return }
        try file.withLock(creating: true) {
            var entries = try file.load()
            guard let previous = entries[key], previous != percent else { return }
            entries[key] = percent
            try file.replace(entries)
        }
    }
}
