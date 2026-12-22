import AppKit
import CoreGraphics
import DisplayCore
import ServiceManagement
import SwiftUI

@main
struct AQPDisplayMenuApp: App {
    @NSApplicationDelegateAdaptor(MenuAppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra("AQP Display", systemImage: "display") {
            MenuContent(model: delegate.model)
        }
        .menuBarExtraStyle(.window)
    }
}

private let displayReconfigured: CGDisplayReconfigurationCallBack = { id, flags, _ in
    guard !flags.contains(.beginConfigurationFlag) else { return }
    Task { @MainActor in
        let model = MenuModel.shared
        if flags.contains(.removeFlag) { model.brightness.displayRemoved(id) }
        model.scheduleReapply()
    }
}

@MainActor
final class MenuAppDelegate: NSObject, NSApplicationDelegate {
    let model = MenuModel.shared
    private var registered = false
    private var workspaceObservers: [any NSObjectProtocol] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
        let result = CGDisplayRegisterReconfigurationCallback(displayReconfigured, nil)
        registered = result == .success
        if !registered {
            model.monitoringError = "Could not monitor display changes (Core Graphics error \(result.rawValue))."
        }
        observeSleep(NSWorkspace.willSleepNotification, .system, waking: false)
        observeSleep(NSWorkspace.didWakeNotification, .system, waking: true)
        observeSleep(NSWorkspace.screensDidSleepNotification, .screens, waking: false)
        observeSleep(NSWorkspace.screensDidWakeNotification, .screens, waking: true)
        model.refresh(starting: true)
        model.scheduleReapply()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if registered {
            _ = CGDisplayRemoveReconfigurationCallback(displayReconfigured, nil)
        }
        for observer in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        model.stopMonitoring()
    }

    private func observeSleep(
        _ name: Notification.Name, _ source: BrightnessSleepSource, waking: Bool
    ) {
        let observer = NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) {
            [weak self] _ in
            MainActor.assumeIsolated {
                guard let model = self?.model else { return }
                if waking {
                    model.brightness.didWake(source)
                    model.scheduleReapply()
                } else {
                    model.brightness.willSleep(source)
                }
            }
        }
        workspaceObservers.append(observer)
    }
}

@MainActor
protocol LoginItemService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
    func openLoginItemsSettings()
}

extension SMAppService: LoginItemService {
    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

// ObservableObject rather than the @Observable macro, chosen while chasing a Swift Testing plugin failure that later
// proved intermittent and unrelated (see ./check); either works.
@MainActor
final class MenuModel: ObservableObject {
    static let shared = MenuModel(
        loginItemService: Bundle.main.bundleURL.pathExtension == "app" ? LaunchAgentLoginItemService(
            mainService: SMAppService.mainApp,
            agentsFolder: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents"),
            appPath: Bundle.main.bundleURL.path,
            legacyStatus: SMAppService.statusForLegacyPlist(at:)
        ) : nil
    )

    @Published private(set) var displays: [DisplayInfo] = []
    @Published private(set) var favoritesByDisplay: [CGDirectDisplayID: Set<ScaleSelection>] = [:]
    @Published private(set) var errorMessage: String?
    @Published private(set) var favoritesError: String?
    @Published var monitoringError: String?
    @Published private(set) var loginItemStatus: SMAppService.Status = .notRegistered
    @Published private(set) var loginItemError: String?
    @Published private(set) var scaleListOptions: [CGDirectDisplayID: ScaleListOptions] = [:]
    @Published private(set) var scaleListState: ScaleListState?
    let brightness = BrightnessMenuModel()

    private let provider: any DisplayProvider
    private let scaleListServices: ScaleListServices
    private let switcher = CoreGraphicsModeSwitcher()
    private let preferences = ScalePreferences()
    private let favoriteScales = FavoriteScales()
    private let loginItemService: (any LoginItemService)?
    private var pendingReapply: Task<Void, Never>?

    init(
        loginItemService: (any LoginItemService)?,
        provider: any DisplayProvider = CoreGraphicsDisplayProvider(),
        scaleListServices: ScaleListServices = ScaleListServices()
    ) {
        self.loginItemService = loginItemService
        self.provider = provider
        self.scaleListServices = scaleListServices
    }

    var showsOpenAtLogin: Bool { loginItemService != nil }

    func refreshLoginItemStatus() {
        guard let loginItemService else { return }
        loginItemStatus = loginItemService.status
    }

    func setOpenAtLogin(_ enabled: Bool) {
        guard let loginItemService else { return }
        defer { refreshLoginItemStatus() }
        do {
            if enabled {
                try loginItemService.register()
            } else {
                try loginItemService.unregister()
            }
            loginItemError = nil
        } catch {
            loginItemError = "Could not update Open at Login: \(error.localizedDescription)"
        }
    }

    func openLoginItemsSettings() {
        loginItemService?.openLoginItemsSettings()
    }

    func refresh(starting: Bool = false) {
        do {
            displays = try provider.displays()
            if starting { brightness.displaysChanged(displays, read: false) }
            refreshFavorites()
            refreshScaleListOptions()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func scheduleReapply() {
        pendingReapply?.cancel()
        pendingReapply = Task {
            do {
                try await Task.sleep(for: .seconds(2))
            } catch {
                return
            }
            refreshAndReapply()
        }
    }

    func stopMonitoring() {
        pendingReapply?.cancel()
        brightness.stop()
    }

    private func refreshAndReapply() {
        do {
            let online = try provider.displays()
            let report = reapply(displays: online, preferences: preferences, switcher: switcher, dryRun: false)
            let refreshed = try provider.displays()
            brightness.displaysChanged(refreshed)
            displays = refreshed
            refreshFavorites()
            refreshScaleListOptions()
            errorMessage = report.hadErrors ? report.lines.joined(separator: "\n") : nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func refreshFavorites() {
        do {
            let entries = try displays.map { display in
                (display.id, try favoriteScales.favoriteSelections(for: display))
            }
            favoritesByDisplay = Dictionary(uniqueKeysWithValues: entries)
            favoritesError = nil
        } catch {
            favoritesByDisplay = [:]
            favoritesError = "Could not read favorites: \(error.localizedDescription)"
        }
    }

    var isChangingScaleList: Bool {
        if case .working = scaleListState { return true }
        return false
    }

    func refreshScaleListOptions() {
        guard !isChangingScaleList else { return }
        scaleListOptions = Dictionary(uniqueKeysWithValues: displays.compactMap { display in
            scaleListServices.options(for: display).map { (display.id, $0) }
        })
    }

    func requestScaleListChange(_ action: ScaleListAction, for display: DisplayInfo) {
        guard !display.isBuiltin, !isChangingScaleList,
              let change = scaleListOptions[display.id]?.change(for: action) else { return }
        scaleListState = .confirming(display, change)
    }

    func cancelScaleListConfirmation() {
        if case .confirming = scaleListState { scaleListState = nil }
    }

    func dismissScaleListResult() {
        if case .result = scaleListState { scaleListState = nil }
    }

    func confirmScaleListChange(_ displayed: ScaleListChange, for display: DisplayInfo) async {
        guard case let .confirming(selected, confirmed, _) = scaleListState,
              selected.id == display.id, confirmed == displayed else { return }
        do {
            displays = try provider.displays()
            refreshScaleListOptions()
            guard let live = displays.first(where: {
                !$0.isBuiltin && ($0.id, $0.vendor, $0.product, $0.serial) ==
                    (selected.id, selected.vendor, selected.product, selected.serial)
            }) else {
                scaleListState = .result(message: "\(selected.name) is no longer connected.",
                                         displayName: selected.name, isError: true)
                return
            }
            let options = scaleListOptions[live.id]
            guard let latest = options?.change(for: confirmed.action) else {
                let reason: String?
                let message: String
                switch confirmed.action {
                case .install:
                    reason = options?.blockedReason ?? options?.installReason
                    message = "The scale list for \(live.name) is already up to date."
                case .undo:
                    reason = options?.blockedReason ?? options?.undoError
                    message = "There is no scale list change to undo for \(live.name)."
                }
                scaleListState = .result(message: reason ?? message, displayName: live.name, isError: reason != nil)
                return
            }
            guard latest == confirmed else {
                scaleListState = .confirming(live, latest, notice: "The scale list changed. Review it again.")
                return
            }
            scaleListState = .working(displayName: live.name)
            try await latest.apply(to: live, makeInstaller: scaleListServices.makeInstaller)
            let matchingDisplays = displays.filter { !$0.isBuiltin && $0.vendor == live.vendor && $0.product == live.product }
            scaleListState = .result(
                message: matchingDisplays.count > 1
                    ? "Unplug and replug the cable for each monitor of this model to load the scale list."
                    : "Unplug and replug the cable for \(live.name) to load the scale list.",
                displayName: live.name, isError: false
            )
        } catch let error as OverrideInstallationError where error.isCancelled {
            scaleListState = nil
        } catch {
            let message = (error as? OverrideInstallationError)?.displayMessage ?? error.localizedDescription
            scaleListState = .result(message: message, displayName: selected.name, isError: true)
        }
        refreshScaleListOptions()
    }

    func toggleFavorite(_ selection: ScaleSelection, for display: DisplayInfo) {
        do {
            try favoriteScales.toggle(selection, for: display)
            refreshFavorites()
        } catch {
            favoritesError = "Could not update favorites: \(error.localizedDescription)"
        }
    }

    func apply(_ selection: ScaleSelection, to display: DisplayInfo) {
        do {
            displays = try provider.displays()
            guard let live = displays.first(where: {
                ($0.id, $0.vendor, $0.product, $0.serial) == (display.id, display.vendor, display.product, display.serial)
            }) else {
                errorMessage = "\(display.name) is no longer connected."
                return
            }
            guard let option = selection.option(for: live) else {
                errorMessage = "Scale \(selection) is no longer available on \(live.name)."
                return
            }
            let mode = bestMode(for: option, current: live.currentMode)
            try applyScale(mode, to: live, preferences: preferences, switcher: switcher)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        refresh()
    }
}
