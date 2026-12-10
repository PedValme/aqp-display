import DisplayCore

@MainActor
func runFavorites(
    _ arguments: [String],
    displays: () throws -> [DisplayInfo],
    favorites: FavoriteScales,
    writeLine: (String) -> Void
) throws {
    let syntax = UsageError(message: "Use 'favorites <display>' or 'favorite add|remove <display> <width>[x<height>]'.")
    if arguments.first == "favorites" {
        guard arguments.count == 2, !arguments[1].isEmpty, !arguments[1].hasPrefix("-") else { throw syntax }
        let display = try selectDisplay(arguments[1], from: displays())
        for size in try favorites.favorites(for: display) {
            let marker = size == display.currentMode?.pointsSize ? "* " : "  "
            writeLine("\(marker)\(size)")
        }
        return
    }

    guard arguments.first == "favorite", arguments.count == 4,
          arguments[1] == "add" || arguments[1] == "remove",
          !arguments[2].isEmpty, !arguments[2].hasPrefix("-") else { throw syntax }
    let request = try ScaleRequest(arguments[3])
    let display = try selectDisplay(arguments[2], from: displays())
    if arguments[1] == "add" {
        let option = try request.select(from: scaleOptions(for: display))
        try favorites.add(option.size, for: display)
    } else {
        let matches = try favorites.favorites(for: display).filter(request.matches)
        guard let size = matches.first else {
            throw UsageError(message: "No favorite matches \(arguments[3]) for \(display.name).")
        }
        guard matches.count == 1 else {
            let sizes = matches.map(\.description).joined(separator: ", ")
            throw UsageError(message: "Width \(request.width) matches multiple favorites. Specify one of: \(sizes).")
        }
        try favorites.remove(size, for: display)
    }
}
