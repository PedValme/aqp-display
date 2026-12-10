import Foundation

public enum DisplayListFormatter {
    public static func text(_ displays: [DisplayInfo]) -> String {
        displays.map { display in
            let vendor = String(display.vendor, radix: 16)
            let product = String(display.product, radix: 16)
            let currentMode = display.currentMode.map(modeText) ?? "current mode unavailable"
            let kind = display.currentScaleKind.map { " (\($0.rawValue))" } ?? ""
            let header = "\(display.id) \(display.name) (vendor 0x\(vendor), product 0x\(product), main: \(display.isMain)) — \(currentMode)\(kind)"
            let currentScale = display.currentMode.flatMap { $0.isHiDPI ? $0.pointsSize : nil }
            var scales = Set(display.modes.filter(\.isHiDPI).map(\.pointsSize))
            if let currentScale { scales.insert(currentScale) }
            let scaleLines = scales
                .sorted { ($0.width, $0.height) < ($1.width, $1.height) }
                .map { scale in
                    let marker = scale == currentScale ? "* " : "  "
                    return "  \(marker)\(scale)"
                }
            return ([header] + scaleLines).joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    public static func json(_ displays: [DisplayInfo]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(displays)
    }

    public static func modeText(_ mode: DisplayModeInfo) -> String {
        let refreshRate = String(format: "%g", locale: Locale(identifier: "en_US_POSIX"), mode.refreshRate)
        return "looks like \(mode.pointsSize) (pixels \(mode.pixelWidth)x\(mode.pixelHeight)) @ \(refreshRate) Hz"
    }
}
