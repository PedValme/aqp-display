import Foundation

public func applyScale(
    _ mode: DisplayModeInfo,
    to display: DisplayInfo,
    preferences: ScalePreferences,
    switcher: any ModeSwitcher
) throws {
    try preferences.save(mode.scaleSelection, for: display) {
        try switcher.setMode(display: display.id, modeID: mode.ioDisplayModeID)
    }
}

public struct ReapplyReport {
    public fileprivate(set) var lines: [String] = []
    public fileprivate(set) var hadErrors = false
}

public final class ScaleReapplyLimiter {
    private let now: () -> ContinuousClock.Instant
    private var attemptsByDisplay: [String: (count: Int, lastNeeded: ContinuousClock.Instant)] = [:]

    public init(now: @escaping () -> ContinuousClock.Instant = { ContinuousClock().now }) {
        self.now = now
    }

    public func reset(for display: DisplayInfo) {
        attemptsByDisplay.removeValue(forKey: display.preferenceKey)
    }

    fileprivate func allowsAttempt(for key: String) -> Bool {
        let instant = now()
        let count: Int
        if let previous = attemptsByDisplay[key], previous.lastNeeded.duration(to: instant) < .seconds(60) {
            count = previous.count
        } else {
            count = 0
        }
        // A held-back attempt also restarts the quiet period.
        attemptsByDisplay[key] = (min(count + 1, 3), instant)
        return count < 3
    }
}

public func reapply(
    displays: [DisplayInfo],
    preferences: ScalePreferences,
    switcher: any ModeSwitcher
) -> [String] {
    reapply(displays: displays, preferences: preferences, switcher: switcher, dryRun: false).lines
}

public func reapply(
    displays: [DisplayInfo],
    preferences: ScalePreferences,
    switcher: any ModeSwitcher,
    dryRun: Bool
) -> ReapplyReport {
    reapply(displays: displays, preferences: preferences, switcher: switcher, dryRun: dryRun, limiter: nil)
}

public func reapply(
    displays: [DisplayInfo],
    preferences: ScalePreferences,
    switcher: any ModeSwitcher,
    dryRun: Bool,
    limiter: ScaleReapplyLimiter?
) -> ReapplyReport {
    do {
        return try preferences.withSavedScales(dryRun: dryRun) { saved in
            performReapply(displays: displays, saved: saved, switcher: switcher, dryRun: dryRun, limiter: limiter)
        }
    } catch {
        return ReapplyReport(lines: ["Could not access scale preferences: \(error.localizedDescription)"], hadErrors: true)
    }
}

private func performReapply(
    displays: [DisplayInfo],
    saved: [String: ScaleSelection],
    switcher: any ModeSwitcher,
    dryRun: Bool,
    limiter: ScaleReapplyLimiter?
) -> ReapplyReport {
    var report = ReapplyReport()
    for display in displays {
        let label = "\(display.id) \(display.name)"
        let key = display.preferenceKey
        guard let selection = saved[key] else {
            report.lines.append("\(label): no saved scale.")
            continue
        }
        guard !selection.matches(display.currentMode) else {
            report.lines.append("\(label): already at \(selection).")
            continue
        }
        guard let option = selection.option(for: display) else {
            report.lines.append("\(label): saved scale \(selection) is unavailable.")
            continue
        }

        let mode = bestMode(for: option, current: display.currentMode)
        let description = "\(DisplayListFormatter.modeText(mode)), mode ID \(mode.ioDisplayModeID)"
        if dryRun {
            report.lines.append("\(label): would switch to \(description).")
            continue
        }
        if let limiter, !limiter.allowsAttempt(for: key) {
            report.lines.append(
                "\(label): keeps leaving its saved scale \(selection), so it was not applied again. Choose a scale to retry."
            )
            report.hadErrors = true
            continue
        }
        do {
            try switcher.setMode(display: display.id, modeID: mode.ioDisplayModeID)
            report.lines.append("\(label): switched to \(description).")
        } catch {
            report.lines.append("\(label): could not switch to \(selection): \(error.localizedDescription)")
            report.hadErrors = true
        }
    }
    return report
}
