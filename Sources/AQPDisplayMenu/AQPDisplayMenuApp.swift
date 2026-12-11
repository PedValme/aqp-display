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

private let displayReconfigured: CGDisplayReconfigurationCallBack = { _, _, _ in
    Task { @MainActor in
        MenuModel.shared.scheduleReapply()
    }
}

@MainActor
final class MenuAppDelegate: NSObject, NSApplicationDelegate {
    let model = MenuModel.shared
    private var registered = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
        let result = CGDisplayRegisterReconfigurationCallback(displayReconfigured, nil)
        registered = result == .success
        if !registered {
            model.monitoringError = "Could not monitor display changes (Core Graphics error \(result.rawValue))."
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didWake(_:)), name: NSWorkspace.didWakeNotification, object: nil
        )
        model.refresh()
        model.scheduleReapply()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if registered {
            _ = CGDisplayRemoveReconfigurationCallback(displayReconfigured, nil)
        }
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        model.stopMonitoring()
    }

    @objc private nonisolated func didWake(_ notification: Notification) {
        Task { @MainActor in
            MenuModel.shared.scheduleReapply()
        }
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
        loginItemService: Bundle.main.bundleURL.pathExtension == "app" ? SMAppService.mainApp : nil
    )

    @Published private(set) var displays: [DisplayInfo] = []
    @Published private(set) var favoritesByDisplay: [CGDirectDisplayID: Set<PointsSize>] = [:]
    @Published private(set) var errorMessage: String?
    @Published private(set) var favoritesError: String?
    @Published var monitoringError: String?
    @Published private(set) var loginItemStatus: SMAppService.Status = .notRegistered
    @Published private(set) var loginItemError: String?

    private let provider = CoreGraphicsDisplayProvider()
    private let switcher = CoreGraphicsModeSwitcher()
    private let preferences = ScalePreferences()
    private let favoriteScales = FavoriteScales()
    private let loginItemService: (any LoginItemService)?
    private var pendingReapply: Task<Void, Never>?

    init(loginItemService: (any LoginItemService)?) {
        self.loginItemService = loginItemService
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

    func refresh() {
        do {
            displays = try provider.displays()
            refreshFavorites()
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
    }

    private func refreshAndReapply() {
        do {
            displays = try provider.displays()
            let report = reapply(displays: displays, preferences: preferences, switcher: switcher, dryRun: false)
            displays = try provider.displays()
            refreshFavorites()
            errorMessage = report.hadErrors ? report.lines.joined(separator: "\n") : nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func refreshFavorites() {
        do {
            let entries = try displays.map { display in
                (display.id, Set(try favoriteScales.favorites(for: display)))
            }
            favoritesByDisplay = Dictionary(uniqueKeysWithValues: entries)
            favoritesError = nil
        } catch {
            favoritesByDisplay = [:]
            favoritesError = "Could not read favorites: \(error.localizedDescription)"
        }
    }

    func toggleFavorite(_ size: PointsSize, for display: DisplayInfo) {
        do {
            try favoriteScales.toggle(size, for: display)
            refreshFavorites()
        } catch {
            favoritesError = "Could not update favorites: \(error.localizedDescription)"
        }
    }

    func apply(_ size: PointsSize, to display: DisplayInfo) {
        do {
            displays = try provider.displays()
            guard let live = displays.first(where: {
                ($0.id, $0.vendor, $0.product, $0.serial) == (display.id, display.vendor, display.product, display.serial)
            }) else {
                errorMessage = "\(display.name) is no longer connected."
                return
            }
            guard let option = scaleOptions(for: live).first(where: { $0.size == size }) else {
                errorMessage = "Scale \(size) is no longer available on \(live.name)."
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
