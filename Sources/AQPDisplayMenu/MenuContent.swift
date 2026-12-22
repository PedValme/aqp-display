import AppKit
import DisplayCore
import ServiceManagement
import SwiftUI

struct MenuContent: View {
    @ObservedObject var model: MenuModel
    @AppStorage("show1xSizes") private var show1xSizes = false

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
                            DisplayScaleControls(display: display, show1xSizes: show1xSizes,
                                                 favorites: model.favoritesByDisplay[display.id] ?? [],
                                                 scaleList: ScaleListControls(model: model, display: display),
                                                 brightness: model.brightness.row(for: display)) { selection in
                                model.apply(selection, to: display)
                            } toggleFavorite: { selection in
                                model.toggleFavorite(selection, for: display)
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
                }
                Toggle("Show 1x Sizes", isOn: $show1xSizes)
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }
                    .keyboardShortcut("q")
                    .disabled(model.isChangingScaleList)
            }
        }
        .padding(14)
        .frame(width: 340)
        .onAppear {
            model.refreshFavorites()
            model.refreshLoginItemStatus()
            model.refreshScaleListOptions()
            if model.brightness.menuOpened() { model.scheduleReapply() }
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
        if !display.isBuiltin, case let .confirming(selected, change, notice) = model.scaleListState,
           selected.id == display.id {
            confirmation(change, notice: notice)
                .font(.callout)
        } else if let reason = model.scaleListOptions[display.id]?.blockedReason {
            Text(reason)
                .font(.callout)
                .foregroundStyle(.secondary)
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
                if let install = options.install { actionButton(install) }
                if let undo = options.undo { actionButton(undo) }
            }
            .font(.callout)
            .disabled(model.isChangingScaleList)
        }
    }

    private func actionButton(_ change: ScaleListChange) -> some View {
        Button(change.title) { model.requestScaleListChange(change.action, for: display) }
            .accessibilityLabel("\(change.title) for \(display.name)")
    }

    private func confirmation(_ change: ScaleListChange, notice: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let notice {
                Text(notice)
            }
            ForEach(change.confirmationLines, id: \.self) { line in
                Text(line)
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
    let show1xSizes: Bool
    let favorites: Set<ScaleSelection>
    let scaleList: ScaleListControls
    let brightness: BrightnessRowModel?
    let apply: (ScaleSelection) -> Void
    let toggleFavorite: (ScaleSelection) -> Void

    // Use the property wrapper, which also works without the SwiftUI macro plugin.
    private typealias SliderState = State<ScaleSelection?>
    @SliderState private var pendingScale: ScaleSelection?

    private var currentScale: ScaleSelection? { display.currentMode?.scaleSelection }

    private func sliderPosition(in options: [ScaleOption]) -> Binding<Double> {
        Binding(
            get: {
                if let index = options.firstIndex(where: { $0.selection == (pendingScale ?? currentScale) }) {
                    return Double(index)
                }
                guard let currentSize = currentScale?.size else { return 0 }
                let nearest = options.indices.min { left, right in
                    abs(options[left].pointsWidth - currentSize.width) < abs(options[right].pointsWidth - currentSize.width)
                }
                return Double(nearest ?? 0)
            },
            set: { position in
                let index = Int(position.rounded())
                if options.indices.contains(index) { pendingScale = options[index].selection }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(display.name)
                .font(.headline)
            if let pendingScale, pendingScale != currentScale {
                // While dragging, show the scale that releasing the slider will apply.
                Text("Release to apply \(pendingScale.description)")
                    .foregroundStyle(.tint)
                    .monospacedDigit()
            } else if let currentMode = display.currentMode {
                let kind = display.currentScaleKind.map { " · \($0.rawValue)" } ?? ""
                Text("Looks like \(currentMode.scaleSelection.description)\(kind)")
                    .foregroundStyle(.secondary)
            } else {
                Text("Current scale unavailable")
                    .foregroundStyle(.secondary)
            }
            if let brightness {
                BrightnessRow(model: brightness, name: display.name)
                    .id(ObjectIdentifier(brightness))
            }
            let options = scaleOptions(for: display, show1xSizes: show1xSizes)
            let favoriteOptions = favorites.isEmpty ? [] : (show1xSizes ? options : scaleOptions(for: display, show1xSizes: true))
                .filter { favorites.contains($0.selection) }
            if !favoriteOptions.isEmpty {
                HStack {
                    Text("Favorites")
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(favoriteOptions, id: \.selection) { option in
                                let isCurrent = option.selection.matches(display.currentMode)
                                Button {
                                    pendingScale = nil
                                    apply(option.selection)
                                } label: {
                                    HStack(spacing: 4) {
                                        Text(option.label)
                                        if isCurrent {
                                            Image(systemName: "checkmark")
                                                .foregroundStyle(.tint)
                                                .accessibilityHidden(true)
                                        }
                                    }
                                }
                                .buttonStyle(.bordered)
                                .accessibilityAddTraits(isCurrent ? .isSelected : [])
                                .contextMenu {
                                    Button("Remove from Favorites") { toggleFavorite(option.selection) }
                                }
                            }
                        }
                    }
                }
            }
            if options.count > 1 {
                Slider(value: sliderPosition(in: options), in: 0...Double(options.count - 1), step: 1) {
                    Text("Scale")
                } onEditingChanged: { isEditing in
                    if !isEditing, let selection = pendingScale {
                        pendingScale = nil
                        apply(selection)
                    }
                }
                .labelsHidden()
                .accessibilityLabel("Scale for \(display.name)")
                .accessibilityValue((pendingScale ?? currentScale)?.description ?? "Unavailable")
            }
            scaleList
            if options.isEmpty {
                Text("No scale options available.")
                    .foregroundStyle(.secondary)
            }
            ForEach(options, id: \.selection) { option in
                let isFavorite = favorites.contains(option.selection)
                let isCurrent = option.selection.matches(display.currentMode)
                let kind = option.kind(current: display.currentMode)
                let accessibilityLabel = option.label + (kind.map { ", \($0.rawValue)" } ?? "")
                Button {
                    pendingScale = nil
                    apply(option.selection)
                } label: {
                    HStack {
                        Text(option.label)
                        if let kind {
                            Text(kind.rawValue)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if isCurrent {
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
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
                .contextMenu {
                    Button(isFavorite ? "Remove from Favorites" : "Mark as Favorite") {
                        toggleFavorite(option.selection)
                    }
                }
                .padding(.trailing, 14)
            }
        }
        .onChange(of: show1xSizes) { pendingScale = nil }
    }
}
