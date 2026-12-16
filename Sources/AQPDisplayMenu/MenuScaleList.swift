import DisplayCore
import Foundation

enum ScaleListAction {
    case install, undo

    var title: String {
        switch self {
        case .install: "Add More Scales…"
        case .undo: "Undo Scale List Change…"
        }
    }

    var confirmTitle: String {
        switch self {
        case .install: "Install"
        case .undo: "Undo"
        }
    }
}

enum InstalledScaleList: Equatable {
    case read(DisplayOverride?)
    case unreadable(String)
}

struct ScaleListChange: Equatable {
    enum Target: Equatable {
        case install(DisplayOverride)
        case undo(OverrideBackup)
    }

    let target: Target
    let installed: InstalledScaleList

    var action: ScaleListAction {
        switch target {
        case .install: .install
        case .undo: .undo
        }
    }

    var diff: OverrideDiff? {
        guard case let .read(current) = installed else { return nil }
        let entries: [OverrideEntry]
        switch target {
        case let .install(proposed): entries = proposed.entries
        case let .undo(backup): entries = backup.displayOverride?.entries ?? []
        }
        return OverrideDiff(installed: current?.entries ?? [], proposed: entries)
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
    case confirming(DisplayInfo, ScaleListChange)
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
        let installed: InstalledScaleList
        do {
            installed = .read(try loadInstalled(display.vendor, display.product))
        } catch {
            installed = .unreadable(error.localizedDescription)
        }

        var options = ScaleListOptions()
        do {
            if let backup = try loadBackup(display.vendor, display.product) {
                options.undo = ScaleListChange(target: .undo(backup), installed: installed)
            }
        } catch {
            options.undoError = "Could not read undo history: \(error.localizedDescription)"
        }

        guard let native = nativePixelSize(display) else {
            options.installReason = "Native pixel size unavailable."
            return options
        }
        switch installed {
        case let .unreadable(message):
            options.installReason = "Could not read the installed scale list: \(message)"
        case let .read(current):
            do {
                let plan = try OverridePlan(nativeWidth: native.width, nativeHeight: native.height)
                let proposed = current?.replacingEntries(with: plan.entries)
                    ?? DisplayOverride(vendor: display.vendor, product: display.product, entries: plan.entries)
                if !OverrideDiff(installed: current?.entries ?? [], proposed: plan.entries).isEmpty {
                    options.install = ScaleListChange(target: .install(proposed), installed: installed)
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
        }
        return options
    }
}
