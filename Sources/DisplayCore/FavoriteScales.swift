import Foundation

public struct FavoriteScales {
    public static var defaultURL: URL {
        URL.applicationSupportDirectory.appending(path: "aqp-display/favorites.json")
    }

    private let file: ScaleFile<Set<ScaleSelection>>

    public init(url: URL = FavoriteScales.defaultURL) {
        file = ScaleFile(url: url)
    }

    public func favorites(for display: DisplayInfo) throws -> [PointsSize] {
        try Set((file.load()[display.preferenceKey] ?? []).map(\.size)).sorted {
            ($0.width, $0.height) < ($1.width, $1.height)
        }
    }

    public func isFavorite(_ size: PointsSize, for display: DisplayInfo) throws -> Bool {
        try file.load()[display.preferenceKey]?.contains { $0.size == size } ?? false
    }

    public func favoriteSelections(for display: DisplayInfo) throws -> Set<ScaleSelection> {
        let defaults = scaleOptions(for: display)
        return try Set((file.load()[display.preferenceKey] ?? []).map { selection in
            guard selection.isHiDPI == nil else { return selection }
            return defaults.first { $0.size == selection.size }?.selection ?? selection
        })
    }

    public func add(_ size: PointsSize, for display: DisplayInfo) throws {
        let legacy = ScaleSelection(size: size)
        let defaultSelection = legacy.option(for: display)?.selection
        try update(for: display) { selections in
            if let defaultSelection, selections.contains(defaultSelection) { return }
            selections.insert(legacy)
        }
    }

    public func remove(_ size: PointsSize, for display: DisplayInfo) throws {
        try update(for: display) { $0 = $0.filter { $0.size != size } }
    }

    public func toggle(_ size: PointsSize, for display: DisplayInfo) throws {
        try update(for: display) { selections in
            let remaining = selections.filter { $0.size != size }
            if remaining == selections {
                selections.insert(ScaleSelection(size: size))
            } else {
                selections = remaining
            }
        }
    }

    public func toggle(_ selection: ScaleSelection, for display: DisplayInfo) throws {
        let legacy = ScaleSelection(size: selection.size)
        let representsLegacy = legacy.option(for: display)?.selection == selection
        try update(for: display) { selections in
            let removed = selections.remove(selection) != nil
            let removedLegacy = representsLegacy && selections.remove(legacy) != nil
            if !removed && !removedLegacy { selections.insert(selection) }
        }
    }

    private func update(for display: DisplayInfo, _ change: (inout Set<ScaleSelection>) -> Void) throws {
        try file.withLock(creating: true) {
            var favorites = try file.load()
            let key = display.preferenceKey
            let previous = favorites[key] ?? []
            var selections = previous
            change(&selections)
            guard selections != previous else { return }
            favorites[key] = selections.isEmpty ? nil : selections
            try file.replace(favorites)
        }
    }
}
