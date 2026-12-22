import CoreGraphics
import DisplayCore
import SwiftUI

@MainActor
final class BrightnessMenuModel {
    fileprivate struct Connection: Hashable {
        let vendor: UInt32
        let product: UInt32
        let serial: UInt32
        let location: String?
        let fallbackID: CGDirectDisplayID?

        init(_ display: DisplayInfo) {
            vendor = display.vendor
            product = display.product
            serial = display.serial
            location = display.location
            fallbackID = location == nil ? display.id : nil
        }
    }

    private var presence = BrightnessPresence<Connection> { [$0.vendor, $0.product, $0.serial] }
    private var rows: [CGDirectDisplayID: BrightnessRowModel] = [:]
    private let makeControl: (DisplayInfo) -> BrightnessControl?

    init(makeControl: @escaping (DisplayInfo) -> BrightnessControl? = { BrightnessControl(display: $0) }) {
        self.makeControl = makeControl
    }

    func row(for display: DisplayInfo) -> BrightnessRowModel? {
        guard let row = rows[display.id], row.control.matches(display) else { return nil }
        return row
    }

    @discardableResult
    func menuOpened() -> Bool {
        let needsSettle = presence.menuOpened()
        for row in rows.values { row.control.requestRead(.menuOpened) }
        return needsSettle
    }

    func displayRemoved(_ id: CGDirectDisplayID) {
        guard let row = rows[id] else { return }
        presence.didRemove(row.connection)
        row.control.suspend()
    }

    func willSleep(_ source: BrightnessSleepSource) {
        presence.willSleep(source)
        stop()
    }

    func didWake(_ source: BrightnessSleepSource) {
        presence.didWake(source)
        stop()
    }

    func displaysChanged(_ displays: [DisplayInfo], read: Bool = true) {
        guard !presence.isSleeping else { return }
        let external = displays.filter { !$0.isBuiltin }
        let ids = Set(external.map(\.id))
        let returned = presence.settle(Set(external.map(Connection.init)))
        for id in Set(rows.keys).subtracting(ids) {
            rows.removeValue(forKey: id)?.control.suspend()
        }
        for display in external {
            if row(for: display) == nil {
                rows[display.id]?.control.suspend()
                rows[display.id] = makeControl(display).map { BrightnessRowModel(display: display, control: $0) }
            }
            guard let row = rows[display.id] else { continue }
            row.control.resume()
            if read {
                row.control.requestRead(returned.contains(row.connection) ? .reconnect : .displayChange)
            }
        }
    }

    func stop() {
        for row in rows.values { row.control.suspend() }
    }
}

@MainActor
final class BrightnessRowModel: ObservableObject {
    let control: BrightnessControl
    fileprivate let connection: BrightnessMenuModel.Connection
    @Published private(set) var value: BrightnessControl.Value = .loading
    @Published private(set) var error: String?
    @Published private(set) var suspended = false

    init(display: DisplayInfo, control: BrightnessControl) {
        self.control = control
        connection = BrightnessMenuModel.Connection(display)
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
