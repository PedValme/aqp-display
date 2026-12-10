import CoreGraphics
import Foundation

public protocol ModeSwitcher {
    func setMode(display: CGDirectDisplayID, modeID: Int32) throws
}

public struct CoreGraphicsModeSwitcher: ModeSwitcher {
    public init() {}

    public func setMode(display: CGDirectDisplayID, modeID: Int32) throws {
        guard let mode = displayModes(for: display).first(where: { $0.ioDisplayModeID == modeID }) else {
            throw ModeSwitchError(message: "Mode \(modeID) is unavailable on display \(display).")
        }

        var config: CGDisplayConfigRef?
        defer {
            if let config { _ = CGCancelDisplayConfiguration(config) }
        }
        try check(CGBeginDisplayConfiguration(&config), operation: "begin configuration")
        guard let activeConfig = config else {
            throw ModeSwitchError(message: "Core Graphics returned no display configuration.")
        }
        try check(CGConfigureDisplayWithDisplayMode(activeConfig, display, mode, nil), operation: "configure mode \(modeID)")
        let result = CGCompleteDisplayConfiguration(activeConfig, .permanently)
        config = nil // Completion invalidates the configuration even on failure.
        try check(result, operation: "complete configuration")
    }

    private func check(_ result: CGError, operation: String) throws {
        guard result == .success else {
            throw ModeSwitchError(message: "Could not \(operation) (Core Graphics error \(result.rawValue)).")
        }
    }
}

private struct ModeSwitchError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
