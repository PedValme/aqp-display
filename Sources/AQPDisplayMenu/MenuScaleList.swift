import DisplayCore
import Foundation

enum ScaleListAction {
    case install, undo

    var confirmTitle: String {
        switch self {
        case .install: "Install"
        case .undo: "Undo"
        }
    }
}

struct ScaleListChange: Equatable {
    enum Target: Equatable {
        case install(DisplayOverride)
        case undo(OverrideBackup, replacesLaterChanges: Bool)
    }

    let target: Target
    let installed: DisplayOverride?

    var action: ScaleListAction {
        switch target {
        case .install: .install
        case .undo: .undo
        }
    }

    var diff: OverrideDiff {
        diff(ignoringVariants: false)
    }

    private func diff(ignoringVariants: Bool) -> OverrideDiff {
        let entries: [OverrideEntry]
        switch target {
        case let .install(proposed): entries = proposed.entries
        case let .undo(backup, _): entries = backup.displayOverride?.entries ?? []
        }
        let previous = installed?.entries ?? []
        func sizes(_ entries: [OverrideEntry]) -> [OverrideEntry] {
            entries.map { OverrideEntry(width: $0.width, height: $0.height) }
        }
        return ignoringVariants
            ? OverrideDiff(installed: sizes(previous), proposed: sizes(entries))
            : OverrideDiff(installed: previous, proposed: entries)
    }

    private var replacesScaleList: Bool {
        action == .install && !diff.removed.isEmpty
    }

    var title: String {
        switch action {
        case .install: replacesScaleList ? "Replace Scale List…" : "Add More Scales…"
        case .undo: "Undo Scale List Change…"
        }
    }

    var confirmationLines: [String] {
        var lines: [String] = []
        switch target {
        case .install:
            if replacesScaleList {
                lines.append("This replaces the current scale list. Another app may have created it. You can undo this change.")
            }
        case let .undo(backup, replacesLaterChanges):
            lines.append(backup.displayOverride == nil
                ? "The added scale list will be removed."
                : "The previous scale list will be restored.")
            if replacesLaterChanges {
                lines.append("Any changes made since then will be replaced.")
            }
        }
        let sizes = diff(ignoringVariants: true)
        let added = sizes.added.count
        let removed = sizes.removed.count
        if added > 0 {
            lines.append("Up to \(added) \(added == 1 ? "size" : "sizes") will be added.")
        }
        if removed > 0 {
            lines.append("\(removed) \(removed == 1 ? "size" : "sizes") will be removed.")
        }
        if added == 0 && removed == 0 && !diff.isEmpty {
            lines.append("The scale list will be updated.")
        }
        return lines
    }

    @MainActor
    func apply(to display: DisplayInfo, makeInstaller: @escaping @Sendable () -> any OverrideInstaller) async throws {
        let payload: Data?
        switch target {
        case let .install(proposed): payload = try proposed.propertyListData()
        case .undo: payload = nil
        }
        let vendor = display.vendor
        let product = display.product
        try await Task.detached {
            let installer = makeInstaller()
            if let payload {
                try installer.install(DisplayOverride(propertyList: payload))
            } else {
                try installer.undo(vendor: vendor, product: product)
            }
        }.value
    }
}

struct ScaleListOptions {
    var blockedReason: String?
    var install: ScaleListChange?
    var installReason: String?
    var undo: ScaleListChange?
    var undoError: String?

    func change(for action: ScaleListAction) -> ScaleListChange? {
        switch action {
        case .install: install
        case .undo: undo
        }
    }
}

enum ScaleListState {
    case confirming(DisplayInfo, ScaleListChange, notice: String? = nil)
    case working(displayName: String)
    case result(message: String, displayName: String, isError: Bool)
}

struct ScaleListServices {
    var makeInstaller: @Sendable () -> any OverrideInstaller = { SystemOverrideInstaller() }
    var loadInstalled: (UInt32, UInt32) throws -> DisplayOverride? = installedOverride
    var nativePixelSize: (DisplayInfo) -> (width: UInt32, height: UInt32)? =
        CoreGraphicsDisplayProvider().nativePixelSize
    var loadBackup: (UInt32, UInt32) throws -> OverrideBackup? = SystemOverrideInstaller().undoBackup

    func options(for display: DisplayInfo) -> ScaleListOptions? {
        guard !display.isBuiltin else { return nil }
        let current: DisplayOverride?
        do {
            current = try loadInstalled(display.vendor, display.product)
        } catch {
            return ScaleListOptions(
                blockedReason: "This monitor already has a scale list that AQP Display can’t read, so it won’t change it."
            )
        }

        var options = ScaleListOptions()
        var matchesPlan = false
        if let native = nativePixelSize(display) {
            do {
                let plan = try OverridePlan(nativeWidth: native.width, nativeHeight: native.height)
                let proposed = current?.replacingEntries(with: plan.entries)
                    ?? DisplayOverride(vendor: display.vendor, product: display.product, entries: plan.entries)
                matchesPlan = OverrideDiff(installed: current?.entries ?? [], proposed: plan.entries).isEmpty
                if !matchesPlan {
                    options.install = ScaleListChange(target: .install(proposed), installed: current)
                }
            } catch {
                options.installReason = switch error as? OverridePlanError {
                case .invalidNativeSize: "Native pixel size is invalid."
                case .invalidParameters: "Native size exceeds the scale list limits."
                case .tooManyEntries: "The plan has too many scales."
                case .invalidHeight: "A planned scale height is out of range."
                case nil: "Could not compute the scale list."
                }
            }
        } else {
            options.installReason = "Native pixel size unavailable."
        }
        do {
            if let backup = try loadBackup(display.vendor, display.product) {
                options.undo = ScaleListChange(
                    target: .undo(backup, replacesLaterChanges: current != nil && !matchesPlan), installed: current
                )
            }
        } catch {
            options.undoError = "Could not read undo history: \(error.localizedDescription)"
        }
        return options
    }
}
