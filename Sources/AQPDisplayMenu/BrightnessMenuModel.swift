import CoreGraphics
import DisplayCore
import SwiftUI

/// Keeps one control per external display. A display that is new here, or whose control was suspended by its removal or
/// by sleep, gets its saved brightness back: at launch, after a reconnect and on wake.
@MainActor
final class BrightnessMenuModel {
    private var rows: [CGDirectDisplayID: BrightnessRowModel] = [:]
    // Nothing is written while the screens sleep. Opening the menu also ends it, in case a wake notification was missed.
    private var asleep = false
    private let makeControl: (DisplayInfo) -> BrightnessControl?

    init(makeControl: @escaping (DisplayInfo) -> BrightnessControl? = { BrightnessControl(display: $0) }) {
        self.makeControl = makeControl
    }

    func row(for display: DisplayInfo) -> BrightnessRowModel? {
        guard let row = rows[display.id], row.control.matches(display) else { return nil }
        return row
    }

    /// Returns whether the displays must settle again: a wake was missed or a control is still suspended.
    func menuOpened() -> Bool {
        let missedWake = asleep
        asleep = false
        for row in rows.values { row.control.requestRead(.menuOpened) }
        return missedWake || rows.values.contains { $0.control.suspended }
    }

    func displayRemoved(_ id: CGDirectDisplayID) {
        rows[id]?.control.suspend()
    }

    func displaysChanged(_ displays: [DisplayInfo]) {
        guard !asleep else { return }
        let external = displays.filter { !$0.isBuiltin }
        for id in Set(rows.keys).subtracting(external.map(\.id)) {
            rows.removeValue(forKey: id)?.control.suspend()
        }
        for display in external {
            let known = row(for: display)
            if known == nil {
                rows[display.id]?.control.suspend()
                rows[display.id] = makeControl(display).map(BrightnessRowModel.init)
            }
            let returned = known?.control.suspended ?? true
            rows[display.id]?.control.resume()
            rows[display.id]?.control.requestRead(returned ? .restore : .displayChange)
        }
    }

    func willSleep() {
        asleep = true
        suspend()
    }

    func didWake() {
        asleep = false
        suspend()
    }

    /// Ends every operation; the next `displaysChanged` restores the saved values.
    func suspend() {
        for row in rows.values { row.control.suspend() }
    }
}

@MainActor
final class BrightnessRowModel: ObservableObject {
    let control: BrightnessControl
    @Published private(set) var value: BrightnessControl.Value = .loading
    @Published private(set) var error: String?
    @Published private(set) var suspended = false

    init(control: BrightnessControl) {
        self.control = control
        control.onChange = { [weak self] in
            guard let self else { return }
            self.value = self.control.value
            self.error = self.control.error
            self.suspended = self.control.suspended
        }
    }

    func setSliderPercent(_ percent: Double) {
        control.setPercent(percent.rounded())
    }

    func adjustSlider(increasing: Bool) {
        guard case let .available(percent) = value else { return }
        setSliderPercent(percent + (increasing ? 5 : -5))
    }
}
