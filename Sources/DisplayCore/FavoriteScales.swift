import Foundation

public struct FavoriteScales {
    public static var defaultURL: URL {
        URL.applicationSupportDirectory.appending(path: "aqp-display/favorites.json")
    }

    private let file: ScaleFile<Set<PointsSize>>

    public init(url: URL = FavoriteScales.defaultURL) {
        file = ScaleFile(url: url)
    }

    public func favorites(for display: DisplayInfo) throws -> [PointsSize] {
        try (file.load()[display.preferenceKey] ?? []).sorted {
            ($0.width, $0.height) < ($1.width, $1.height)
        }
    }

    public func isFavorite(_ size: PointsSize, for display: DisplayInfo) throws -> Bool {
        try file.load()[display.preferenceKey]?.contains(size) ?? false
    }

    public func add(_ size: PointsSize, for display: DisplayInfo) throws {
        try update(for: display) { $0.insert(size) }
    }

    public func remove(_ size: PointsSize, for display: DisplayInfo) throws {
        try update(for: display) { $0.remove(size) }
    }

    public func toggle(_ size: PointsSize, for display: DisplayInfo) throws {
        try update(for: display) { sizes in
            if sizes.remove(size) == nil { sizes.insert(size) }
        }
    }

    private func update(for display: DisplayInfo, _ change: (inout Set<PointsSize>) -> Void) throws {
        try file.withLock(creating: true) {
            var favorites = try file.load()
            let key = display.preferenceKey
            let previous = favorites[key] ?? []
            var sizes = previous
            change(&sizes)
            guard sizes != previous else { return }
            favorites[key] = sizes.isEmpty ? nil : sizes
            try file.replace(favorites)
        }
    }
}
