import Darwin
import DisplayCore
import Foundation

private let usage = """
Usage: aqp-display list [--json]
       aqp-display scales <display> [--json]
       aqp-display scale <display> <width>[x<height>] [--1x] [--dry-run]
       aqp-display favorites <display>
       aqp-display favorite add <display> <width>[x<height>]
       aqp-display favorite remove <display> <width>[x<height>]
       aqp-display reapply [--dry-run]
       aqp-display override show <display>
       aqp-display override plan <display> [plan options]
       aqp-display override install <display> [plan options] [--yes]
       aqp-display override undo <display> [--yes]
       aqp-display ddc get <display> <vcp>
       aqp-display ddc set <display> <vcp> <value> [--yes] [--allow-power]
       aqp-display input <display> [<value> [--yes]]
       aqp-display --help

Select a display by its numeric ID, 'main', or a case-insensitive part of its name.
Plan options: [--min W] [--max W] [--step N] [--hidpi-from W] [--hidpi-step N] [--out FILE]
VCP codes and values accept decimal or 0x-prefixed hex. Writes with non-terminal stdin require --yes.
VCP power mode writes (0xD6) also require --allow-power. Some monitor and adapter pairs need a physical
replug to recover from DDC power-off.
"""

struct UsageError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct ScaleRequest {
    let width: Int
    let height: Int?

    init(_ argument: String) throws {
        let dimensions = argument.lowercased().split(separator: "x", omittingEmptySubsequences: false)
        let numbers = dimensions.compactMap { Int($0) }
        guard (1...2).contains(dimensions.count), numbers.count == dimensions.count,
              numbers.allSatisfy({ $0 > 0 })
        else { throw UsageError(message: "Invalid scale ‘\(argument)’. Use a positive width or width x height.") }
        width = numbers[0]
        height = numbers.count == 2 ? numbers[1] : nil
    }

    func matches(_ size: PointsSize) -> Bool {
        size.width == width && (height == nil || size.height == height)
    }

    func select(from options: [ScaleOption]) throws -> ScaleOption {
        let exact = options.filter { matches($0.size) }
        if exact.count == 1, let option = exact.first { return option }
        if !exact.isEmpty {
            let sizes = exact.map { $0.size.description }.joined(separator: ", ")
            throw UsageError(message: "Width \(width) matches multiple scales. Specify one of: \(sizes).")
        }

        let nearest = options.sorted { distance(to: $0) < distance(to: $1) }.prefix(3)
        let requested = height.map { "\(width)x\($0)" } ?? String(width)
        let sizes = nearest.map { $0.size.description }.joined(separator: ", ")
        let alternatives = sizes.isEmpty ? "No scale options are available." : "Nearest options: \(sizes)."
        throw UsageError(message: "Scale \(requested) is unavailable. \(alternatives)")
    }

    private func distance(to option: ScaleOption) -> (Int, Int, Int, Int) {
        (abs(option.pointsWidth - width), height.map { abs(option.pointsHeight - $0) } ?? 0,
         option.pointsWidth, option.pointsHeight)
    }
}

private struct ListedScale: Encodable {
    let pointsWidth: Int
    let pointsHeight: Int
    let isCurrent: Bool
    let kind: ScaleKind?
    let modes: [DisplayModeInfo]
}

func scalesOutput(for display: DisplayInfo, json: Bool) throws -> String {
    let options = scaleOptions(for: display)
    let current = display.currentMode?.pointsSize
    if json {
        let entries = options.map {
            ListedScale(pointsWidth: $0.pointsWidth, pointsHeight: $0.pointsHeight,
                        isCurrent: $0.size == current, kind: $0.kind(current: display.currentMode), modes: $0.modes)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return String(decoding: try encoder.encode(entries), as: UTF8.self)
    }
    guard !options.isEmpty else { return "No scale options for \(display.name)." }
    return options.map { option in
        let marker = option.size == current ? "* " : "  "
        let kind = option.kind(current: display.currentMode).map { " (\($0.rawValue))" } ?? ""
        return "\(marker)\(option.size)\(kind)"
    }.joined(separator: "\n")
}

@MainActor
private func run(_ arguments: [String]) throws {
    if arguments.contains("--allow-power"), !arguments.starts(with: ["ddc", "set"]) {
        throw UsageError(message: "--allow-power is only accepted by 'ddc set'.")
    }
    let provider = CoreGraphicsDisplayProvider()
    switch arguments.first {
    case "--help" where arguments.count == 1:
        print(usage)
    case "list" where arguments == ["list"] || arguments == ["list", "--json"]:
        let displays = try provider.displays()
        if arguments.last == "--json" {
            print(String(decoding: try DisplayListFormatter.json(displays), as: UTF8.self))
        } else {
            let output = DisplayListFormatter.text(displays)
            if !output.isEmpty { print(output) }
        }
    case "scales" where arguments.count == 2 || (arguments.count == 3 && arguments.last == "--json"):
        let display = try selectDisplay(arguments[1], from: provider.displays())
        print(try scalesOutput(for: display, json: arguments.count == 3))
    case "scale" where arguments.count >= 3:
        let flags = Set(arguments.dropFirst(3))
        guard flags.isSubset(of: ["--1x", "--dry-run"]), flags.count == arguments.count - 3 else {
            fail(usage, status: EX_USAGE)
        }
        let use1x = flags.contains("--1x")
        let request = try ScaleRequest(arguments[2])
        let display = try selectDisplay(arguments[1], from: provider.displays())
        let options = scaleOptions(for: display, show1xSizes: use1x)
        let option = try request.select(from: use1x ? options.filter { !$0.isHiDPI } : options)
        let mode = bestMode(for: option, current: display.currentMode)
        print("Selected: \(DisplayListFormatter.modeText(mode)), mode ID \(mode.ioDisplayModeID)")
        if flags.contains("--dry-run") { return }

        try applyScale(mode, to: display, preferences: ScalePreferences(), switcher: CoreGraphicsModeSwitcher())
        guard let current = provider.currentMode(for: display.id) else {
            fail("Could not read the current mode for \(display.name).", status: 1)
        }
        print("Current: \(DisplayListFormatter.modeText(current)), mode ID \(current.ioDisplayModeID)")
        if !option.selection.matches(current) {
            fail("\(display.name) did not report the requested scale.", status: 1)
        }
    case "reapply" where arguments == ["reapply"] || arguments == ["reapply", "--dry-run"]:
        let report = reapply(displays: try provider.displays(), preferences: ScalePreferences(),
                             switcher: CoreGraphicsModeSwitcher(), dryRun: arguments.count == 2)
        if report.hadErrors { fail(report.lines.joined(separator: "\n"), status: 1) }
        for line in report.lines { print(line) }
    case "favorites", "favorite":
        try runFavorites(arguments, displays: provider.displays, favorites: FavoriteScales(), writeLine: { print($0) })
    case "override":
        let status = try runOverride(Array(arguments.dropFirst()), displays: provider.displays,
                                     nativePixelSize: provider.nativePixelSize, loadInstalled: installedOverride,
                                     installer: SystemOverrideInstaller(), readLine: { Swift.readLine() },
                                     writeLine: { print($0) }, writeError: writeStandardError)
        if status != 0 { exit(status) }
    case "ddc", "input":
        let status = try runDDC(arguments, displays: provider.displays, controller: DDCController.init(display:),
                                stdinIsTTY: isatty(STDIN_FILENO) != 0, readLine: { Swift.readLine() },
                                writeLine: { print($0) }, writeError: writeStandardError)
        if status != 0 { exit(status) }
    default:
        fail(usage, status: EX_USAGE)
    }
}

private func writeStandardError(_ message: String) {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
}

private func fail(_ message: String, status: Int32) -> Never {
    writeStandardError(message)
    exit(status)
}

@main
struct AQPDisplayCLI {
    @MainActor
    static func main() {
        do {
            try run(Array(CommandLine.arguments.dropFirst()))
        } catch let error as UsageError {
            fail("aqp-display: \(error.localizedDescription)", status: EX_USAGE)
        } catch let error as DisplaySelectionError {
            fail("aqp-display: \(error.localizedDescription)", status: EX_USAGE)
        } catch let error as OverridePlanError {
            fail("aqp-display: \(error.localizedDescription)", status: EX_USAGE)
        } catch {
            fail("aqp-display: \(error.localizedDescription)", status: 1)
        }
    }
}
