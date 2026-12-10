import Foundation

public func applyScale(
    _ mode: DisplayModeInfo,
    to display: DisplayInfo,
    preferences: ScalePreferences,
    switcher: any ModeSwitcher
) throws {
    try preferences.save(mode.pointsSize, for: display) {
        try switcher.setMode(display: display.id, modeID: mode.ioDisplayModeID)
    }
}

public struct ReapplyReport {
    public fileprivate(set) var lines: [String] = []
    public fileprivate(set) var hadErrors = false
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
    do {
        return try preferences.withSavedScales(dryRun: dryRun) { saved in
            performReapply(displays: displays, saved: saved, switcher: switcher, dryRun: dryRun)
        }
    } catch {
        return ReapplyReport(lines: ["Could not access scale preferences: \(error.localizedDescription)"], hadErrors: true)
    }
}

private func performReapply(
    displays: [DisplayInfo],
    saved: [String: PointsSize],
    switcher: any ModeSwitcher,
    dryRun: Bool
) -> ReapplyReport {
    var report = ReapplyReport()
    for display in displays {
        let label = "\(display.id) \(display.name)"
        guard let size = saved[display.preferenceKey] else {
            report.lines.append("\(label): no saved scale.")
            continue
        }
        guard display.currentMode?.pointsSize != size else {
            report.lines.append("\(label): already at \(size).")
            continue
        }
        guard let option = scaleOptions(for: display).first(where: { $0.size == size }) else {
            report.lines.append("\(label): saved scale \(size) is unavailable.")
            continue
        }

        let mode = bestMode(for: option, current: display.currentMode)
        let description = "\(DisplayListFormatter.modeText(mode)), mode ID \(mode.ioDisplayModeID)"
        if dryRun {
            report.lines.append("\(label): would switch to \(description).")
            continue
        }
        do {
            try switcher.setMode(display: display.id, modeID: mode.ioDisplayModeID)
            report.lines.append("\(label): switched to \(description).")
        } catch {
            report.lines.append("\(label): could not switch to \(size): \(error.localizedDescription)")
            report.hadErrors = true
        }
    }
    return report
}
