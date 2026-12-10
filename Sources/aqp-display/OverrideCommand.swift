import DisplayCore
import Foundation

private struct OverrideRequest {
    enum Action: String {
        case show, plan, install, undo
    }

    let action: Action
    let display: String
    var yes = false
    var output: URL?
    var minWidth: UInt32?
    var maxWidth: UInt32?
    var plainStep: UInt32?
    var hiDPIFrom: UInt32?
    var hiDPIStep: UInt32?

    init(_ arguments: [String]) throws {
        guard let verb = arguments.first, let action = Action(rawValue: verb), arguments.count >= 2,
              !arguments[1].hasPrefix("-") else {
            throw UsageError(message: "Use 'override show|plan|install|undo <display>'. See --help.")
        }
        self.action = action
        display = arguments[1]

        var options = arguments.dropFirst(2)
        var seen: Set<String> = []
        while let option = options.popFirst() {
            guard seen.insert(option).inserted else { throw UsageError(message: "Duplicate option \(option).") }
            if option == "--yes", action == .install || action == .undo {
                yes = true
                continue
            }
            guard action == .plan || action == .install,
                  ["--out", "--min", "--max", "--step", "--hidpi-from", "--hidpi-step"].contains(option) else {
                throw UsageError(message: "Unexpected option \(option) for override \(verb). See --help.")
            }
            guard let value = options.popFirst(), !value.isEmpty, !value.hasPrefix("--") else {
                throw UsageError(message: "Missing value for \(option).")
            }
            if option == "--out" {
                output = URL(filePath: value, directoryHint: .notDirectory)
                continue
            }
            guard let pixels = UInt32(value), pixels > 0 else {
                throw UsageError(message: "\(option) requires a positive pixel count.")
            }
            switch option {
            case "--min": minWidth = pixels
            case "--max": maxWidth = pixels
            case "--step": plainStep = pixels
            case "--hidpi-from": hiDPIFrom = pixels
            case "--hidpi-step": hiDPIStep = pixels
            default: break
            }
        }
    }

    func plan(for display: DisplayInfo, width: UInt32, height: UInt32) throws -> DisplayOverride {
        let plan = try OverridePlan(nativeWidth: width, nativeHeight: height, minWidth: minWidth, plainStep: plainStep,
                                    hiDPIFrom: hiDPIFrom, hiDPIStep: hiDPIStep, maxWidth: maxWidth)
        return DisplayOverride(vendor: display.vendor, product: display.product, entries: plan.entries)
    }
}

@MainActor
func runOverride(
    _ arguments: [String],
    displays: () throws -> [DisplayInfo],
    nativePixelSize: (DisplayInfo) -> (width: UInt32, height: UInt32)?,
    loadInstalled: (UInt32, UInt32) throws -> DisplayOverride?,
    installer: any OverrideInstaller,
    readLine: () -> String?,
    writeLine: (String) -> Void,
    writeError: (String) -> Void
) throws -> Int32 {
    let request = try OverrideRequest(arguments)
    let display = try selectDisplay(request.display, from: displays())
    let vendor = display.vendor
    let product = display.product
    let reconnect = "Reconnect the display or log out and in for macOS to read it."

    func confirmed(_ prompt: String) -> Bool {
        writeLine(prompt)
        let answer = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if answer == "y" || answer == "yes" { return true }
        writeError("Cancelled.")
        return false
    }

    func listOtherKeys(in displayOverride: DisplayOverride) {
        let keys = displayOverride.otherKeys
        if !keys.isEmpty { writeLine("Other keys: \(keys.joined(separator: ", "))") }
    }

    switch request.action {
    case .show:
        let installed = try loadInstalled(vendor, product)
        let path = overridePath(vendor: vendor, product: product).path
        if let installed {
            writeLine("\(display.name): override exists at \(path)")
            writeLine(entrySummary(installed.entries))
            listOtherKeys(in: installed)
        } else {
            writeLine("\(display.name): no override at \(path)")
        }
    case .plan, .install:
        guard let native = nativePixelSize(display) else { throw NativeSizeUnavailable(display: display.name) }
        let plan = try request.plan(for: display, width: native.width, height: native.height)
        let installed = try loadInstalled(vendor, product)
        let proposed = installed?.replacingEntries(with: plan.entries) ?? plan
        let diff = OverrideDiff(installed: installed?.entries ?? [], proposed: proposed.entries)
        writeLine("\(display.name) (\(native.width)x\(native.height) native): \(entrySummary(proposed.entries))")
        listOtherKeys(in: proposed)
        writeLine("Added: \(diff.added.count), removed: \(diff.removed.count).")
        for entry in diff.added { writeLine("  + \(entry)") }
        for entry in diff.removed { writeLine("  - \(entry)") }
        if let output = request.output {
            try proposed.writePropertyList(to: output)
            writeLine("Wrote \(output.path).")
        }
        guard request.action == .install else { return 0 }
        if installed != nil, diff.isEmpty {
            writeLine("The installed scale list is already up to date.")
            return 0
        }
        let prompt = diff.removed.isEmpty ? "Install? [y/N]"
            : "This removes \(diff.removed.count) installed scales. Install? [y/N]"
        guard request.yes || confirmed(prompt) else { return 1 }
        try installer.install(proposed)
        writeLine(reconnect)
    case .undo:
        guard request.yes || confirmed("Undo? [y/N]") else { return 1 }
        try installer.undo(vendor: vendor, product: product)
        writeLine(reconnect)
    }
    return 0
}

private func entrySummary(_ entries: [OverrideEntry]) -> String {
    guard let first = entries.min(), let last = entries.max() else { return "0 entries." }
    let count = entries.count == 1 ? "1 entry" : "\(entries.count) entries"
    return "\(count), \(first.width)x\(first.height) to \(last.width)x\(last.height)."
}

private struct NativeSizeUnavailable: LocalizedError {
    let display: String
    var errorDescription: String? { "Could not determine the native pixel size for \(display)." }
}
