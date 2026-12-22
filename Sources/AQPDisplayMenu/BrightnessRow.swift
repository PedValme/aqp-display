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
                        set: { model.control.setPercent($0) }
                    ), in: 0...100, step: 1) {
                        Text("Brightness")
                    } onEditingChanged: { editing in
                        model.control.setEditing(editing)
                    }
                    .labelsHidden()
                    .accessibilityLabel("Brightness for \(name)")
                    .accessibilityValue(percentage)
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
