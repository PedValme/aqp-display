import SwiftUI

struct BrightnessRow: View {
    @ObservedObject var model: BrightnessRowModel
    let name: String

    var body: some View {
        switch model.value {
        case .loading:
            Text("Reading brightness…")
                .foregroundStyle(.secondary)
        case let .unavailable(failure):
            Text(failure.message)
                .foregroundStyle(.secondary)
        case let .available(percent):
            let percentage = "\(Int(percent.rounded()))%"
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Image(systemName: "sun.max")
                        .accessibilityHidden(true)
                    Slider(value: Binding(
                        get: {
                            if case let .available(current) = model.value { return current }
                            return percent
                        },
                        set: { model.setSliderPercent($0) }
                    ), in: 0...100) {
                        Text("Brightness")
                    } onEditingChanged: { editing in
                        model.control.setEditing(editing)
                    }
                    .labelsHidden()
                    .disabled(model.suspended)
                    .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow], phases: [.down, .repeat]) {
                        model.adjustSlider(increasing: $0.key == .rightArrow || $0.key == .upArrow)
                        return .handled
                    }
                    .accessibilityLabel("Brightness for \(name)")
                    .accessibilityValue(percentage)
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: model.adjustSlider(increasing: true)
                        case .decrement: model.adjustSlider(increasing: false)
                        @unknown default: break
                        }
                    }
                    Text(percentage)
                        .monospacedDigit()
                        .accessibilityHidden(true)
                }
                if let error = model.error {
                    Text(error)
                        .foregroundStyle(.secondary)
                }
            }
            .onDisappear { model.control.setEditing(false) }
        }
    }
}
