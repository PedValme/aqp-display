import AppKit
import DisplayCore
import ServiceManagement
import SwiftUI

struct MenuContent: View {
    @ObservedObject var model: MenuModel

    private var orderedDisplays: [DisplayInfo] {
        model.displays.filter { !$0.isBuiltin } + model.displays.filter(\.isBuiltin)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let message = model.monitoringError {
                Text(message)
                    .foregroundStyle(.red)
            }
            if let message = model.errorMessage {
                Text(message)
                    .foregroundStyle(.red)
            }
            if let message = model.favoritesError {
                Text(message)
                    .foregroundStyle(.red)
            }
            scaleListStatus
            if model.displays.isEmpty {
                Text("No online displays.")
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(orderedDisplays, id: \.id) { display in
                            DisplayScaleControls(display: display, options: scaleOptions(for: display),
                                                 favorites: model.favoritesByDisplay[display.id] ?? [],
                                                 scaleList: ScaleListControls(model: model, display: display)) { size in
                                model.apply(size, to: display)
                            } toggleFavorite: { size in
                                model.toggleFavorite(size, for: display)
                            }
                            Divider()
                        }
                    }
                }
                // A ScrollView has no intrinsic height: in a window-style MenuBarExtra a max alone collapses it to
                // zero and only «Quit» shows (seen 2026-11-27).
                .frame(minHeight: 360, maxHeight: 520)
            }
            if model.showsOpenAtLogin {
                if model.loginItemStatus == .requiresApproval {
                    Text("Approve in System Settings → General → Login Items.")
                        .foregroundStyle(.secondary)
                    Button("Open Login Items Settings") { model.openLoginItemsSettings() }
                }
                if let message = model.loginItemError {
                    Text(message)
                        .foregroundStyle(.red)
                }
            }
            HStack {
                if model.showsOpenAtLogin {
                    Toggle("Open at Login", isOn: Binding(
                        get: { model.loginItemStatus == .enabled },
                        set: { model.setOpenAtLogin($0) }
                    ))
                    Spacer()
                }
                Button("Quit") { NSApplication.shared.terminate(nil) }
                    .keyboardShortcut("q")
            }
        }
        .padding(14)
        .frame(width: 340)
        .onAppear {
            model.refreshFavorites()
            model.refreshLoginItemStatus()
            model.refreshScaleListOptions()
        }
    }

    @ViewBuilder
    private var scaleListStatus: some View {
        switch model.scaleListState {
        case let .working(displayName):
            ProgressView("Updating the scale list for \(displayName)…")
                .controlSize(.small)
        case let .result(message, displayName, isError):
            VStack(alignment: .leading, spacing: 4) {
                Text(message)
                    .foregroundStyle(isError ? Color.red : Color.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Dismiss") { model.dismissScaleListResult() }
                    .accessibilityLabel("Dismiss scale list message for \(displayName)")
            }
        default:
            EmptyView()
        }
    }
}

private struct ScaleListControls: View {
    @ObservedObject var model: MenuModel
    let display: DisplayInfo

    var body: some View {
        if !display.isBuiltin, case let .confirming(selected, change) = model.scaleListState,
           selected.id == display.id {
            confirmation(change)
                .font(.callout)
        } else if let options = model.scaleListOptions[display.id],
                  options.install != nil || options.undo != nil || options.installReason != nil || options.undoError != nil {
            VStack(alignment: .leading, spacing: 4) {
                if let reason = options.installReason {
                    Text(reason)
                        .foregroundStyle(.secondary)
                }
                if let error = options.undoError {
                    Text(error)
                        .foregroundStyle(.secondary)
                }
                if options.install != nil { actionButton(.install) }
                if options.undo != nil { actionButton(.undo) }
            }
            .font(.callout)
            .disabled(model.isChangingScaleList)
        }
    }

    private func actionButton(_ action: ScaleListAction) -> some View {
        Button(action.title) { model.requestScaleListChange(action, for: display) }
            .accessibilityLabel("\(action.title) for \(display.name)")
    }

    private func confirmation(_ change: ScaleListChange) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let diff = change.diff {
                let added = diff.added.count
                let removed = diff.removed.count
                // macOS may leave out sizes the Mac or the link cannot drive.
                Text("Up to \(added) \(added == 1 ? "scale" : "scales") will be added.")
                if removed > 0 {
                    Text("\(removed) existing \(removed == 1 ? "entry" : "entries") will be removed.")
                }
            } else {
                Text("Scale counts are unavailable.")
            }
            Text("macOS will ask for an administrator password. Unplug and replug the monitor’s cable afterward.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(change.action.confirmTitle) {
                    Task { await model.confirmScaleListChange(change, for: display) }
                }
                .accessibilityLabel("\(change.action.confirmTitle) scale list change for \(display.name)")
                Button("Cancel") { model.cancelScaleListConfirmation() }
                    .accessibilityLabel("Cancel scale list change for \(display.name)")
            }
        }
    }
}

private struct DisplayScaleControls: View {
    let display: DisplayInfo
    let options: [ScaleOption]
    let favorites: Set<PointsSize>
    let scaleList: ScaleListControls
    let apply: (PointsSize) -> Void
    let toggleFavorite: (PointsSize) -> Void

    // Use the property wrapper, which also works without the SwiftUI macro plugin.
    private typealias SliderState = State<PointsSize?>
    @SliderState private var pendingSize: PointsSize?

    private var currentSize: PointsSize? { display.currentMode?.pointsSize }

    private func label(for size: PointsSize) -> String {
        options.first { $0.size == size }?.label ?? size.description
    }

    private var sliderPosition: Binding<Double> {
        Binding(
            get: {
                if let index = options.firstIndex(where: { $0.size == (pendingSize ?? currentSize) }) {
                    return Double(index)
                }
                guard let currentSize else { return 0 }
                let nearest = options.indices.min { left, right in
                    abs(options[left].pointsWidth - currentSize.width) < abs(options[right].pointsWidth - currentSize.width)
                }
                return Double(nearest ?? 0)
            },
            set: { position in
                let index = Int(position.rounded())
                if options.indices.contains(index) { pendingSize = options[index].size }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(display.name)
                .font(.headline)
            if let pendingSize, pendingSize != currentSize {
                // While dragging, show the scale that releasing the slider will apply.
                Text("Release to apply \(label(for: pendingSize))")
                    .foregroundStyle(.tint)
                    .monospacedDigit()
            } else if let currentMode = display.currentMode {
                let marker = currentMode.isHiDPI ? "" : " · 1x"
                let kind = display.currentScaleKind.map { " · \($0.rawValue)" } ?? ""
                Text("Looks like \(currentMode.pointsSize.description)\(marker)\(kind)")
                    .foregroundStyle(.secondary)
            } else {
                Text("Current scale unavailable")
                    .foregroundStyle(.secondary)
            }
            let favoriteOptions = options.filter { favorites.contains($0.size) }
            if !favoriteOptions.isEmpty {
                HStack {
                    Text("Favorites")
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(favoriteOptions, id: \.size) { option in
                                Button {
                                    pendingSize = nil
                                    apply(option.size)
                                } label: {
                                    HStack(spacing: 4) {
                                        Text(option.label)
                                        if option.size == currentSize {
                                            Image(systemName: "checkmark")
                                                .foregroundStyle(.tint)
                                                .accessibilityHidden(true)
                                        }
                                    }
                                }
                                .buttonStyle(.bordered)
                                .accessibilityAddTraits(option.size == currentSize ? .isSelected : [])
                            }
                        }
                    }
                }
            }
            if options.count > 1 {
                Slider(value: sliderPosition, in: 0...Double(options.count - 1), step: 1) {
                    Text("Scale")
                } onEditingChanged: { isEditing in
                    if !isEditing, let size = pendingSize {
                        pendingSize = nil
                        apply(size)
                    }
                }
                .labelsHidden()
                .accessibilityLabel("Scale for \(display.name)")
                .accessibilityValue((pendingSize ?? currentSize)?.description ?? "Unavailable")
            }
            scaleList
            if options.isEmpty {
                Text("No scale options available.")
                    .foregroundStyle(.secondary)
            }
            ForEach(options, id: \.size) { option in
                let isFavorite = favorites.contains(option.size)
                let kind = option.kind(current: display.currentMode)
                let accessibilityLabel = option.label + (kind.map { ", \($0.rawValue)" } ?? "")
                Button {
                    pendingSize = nil
                    apply(option.size)
                } label: {
                    HStack {
                        Text(option.label)
                        if let kind {
                            Text(kind.rawValue)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if option.size == currentSize {
                            Image(systemName: "checkmark")
                                .accessibilityHidden(true)
                        }
                        if isFavorite {
                            Image(systemName: "star.fill")
                                .foregroundStyle(.yellow)
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isFavorite ? "\(accessibilityLabel), favorite" : accessibilityLabel)
                .accessibilityAddTraits(option.size == currentSize ? .isSelected : [])
                .contextMenu {
                    Button(isFavorite ? "Remove from Favorites" : "Mark as Favorite") {
                        toggleFavorite(option.size)
                    }
                }
                .padding(.trailing, 14)
            }
        }
    }
}
