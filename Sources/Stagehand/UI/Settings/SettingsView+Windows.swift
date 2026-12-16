import SwiftUI
import StagehandCore
import StagehandPlatform

extension SettingsView {
    var windows: some View {
        Group {
            SettingsSection("Layout") {
                SettingsCard {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 10) {
                            Text("Tile gap")
                            Spacer()
                            GapInput(value: $gapInput) { model.gap = $0 }
                                .frame(width: 76, height: TextInputMetrics.height)
                            Text("pt").foregroundStyle(.secondary)
                        }
                        Slider(value: Binding(get: { gapInput }, set: { gapInput = $0.rounded() }), in: GapInput.tileGapBounds) { editing in
                            if !editing, gapInput != model.gap { model.gap = gapInput }
                        }
                        .accessibilityLabel("Gap between tiles")
                        HStack {
                            Text("−200 pt overlap")
                            Spacer()
                            Text("40 pt gap")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .padding(14)
                    Divider()
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 10) {
                            Text("Pane gap")
                            Spacer()
                            GapInput(value: $paneGapInput, bounds: GapInput.paneGapBounds,
                                     accessibilityLabel: "Gap between panes in points") { model.paneGap = $0 }
                                .frame(width: 76, height: TextInputMetrics.height)
                            Text("pt").foregroundStyle(.secondary)
                        }
                        Slider(value: Binding(get: { paneGapInput }, set: { paneGapInput = $0.rounded() }),
                               in: GapInput.paneGapBounds) { editing in
                            if !editing, paneGapInput != model.paneGap { model.paneGap = paneGapInput }
                        }
                        .accessibilityLabel("Gap between panes")
                        HStack {
                            Text("0 pt")
                            Spacer()
                            Text("40 pt gap")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .padding(14)
                }

                WidthPresetsCard(model: model)
            }

            SettingsSection("Parked edge") {
                ParkedEdgeCard(model: model)
            }

            SettingsSection("Spaces") {
                SettingsCard {
                    SettingsRow("Linked ribbons") {
                        Toggle("Linked ribbons", isOn: $model.linkedRibbons)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .help("Moving left or right in one space moves every space's ribbon the same number of tiles, on every display. Each stops at its own end, and the others still move when this space is at its end. Clicking a window moves only its space.")
                    }

                    Divider()

                    SettingsRow("Space") {
                        Picker("Space", selection: $selectedSpaceIndex) {
                            ForEach(model.state.spaces.indices, id: \.self) { index in
                                let count = model.state.spaces[index].windowIDs.count
                                Text("Space \(index + 1) · \(count) \(count == 1 ? "window" : "windows")")
                                    .tag(index)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                    }

                    Divider()

                    SettingsRow("Space color") {
                        HStack(spacing: 8) {
                            HexColorInput(color: model.focusBorderColor(forSpace: selectedSpaceIndex)) { color in
                                model.setFocusBorderColor(color, forSpace: selectedSpaceIndex)
                            }
                            .id(selectedSpaceIndex)
                            .frame(width: 104, height: TextInputMetrics.height)
                            SpaceColorPicker(
                                "Space \(selectedSpaceIndex + 1) border color",
                                model: model,
                                spaceIndex: selectedSpaceIndex,
                                color: model.focusBorderColor(forSpace: selectedSpaceIndex)
                            )
                            .id(selectedSpaceIndex)
                        }
                    }

                    Divider()

                    if model.state.spaces[selectedSpaceIndex].windowIDs.isEmpty {
                        Text(model.isRunning ? "No windows in this space." : "Start Stagehand to see windows in this space.")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 54)
                    } else {
                        ForEach(Array(model.state.spaces[selectedSpaceIndex].windowIDs.enumerated()), id: \.element) { index, id in
                            if index > 0 { Divider() }
                            if let window = model.windows.first(where: { $0.id == id }) {
                                windowRow(window, inSpace: selectedSpaceIndex)
                                    .padding(.horizontal, 14)
                                    .frame(minHeight: 48)
                            }
                        }
                    }
                }
            }
        }
    }


    private func windowRow(_ window: WindowRecord, inSpace spaceIndex: Int) -> some View {
        HStack(spacing: 10) {
            PhosphorIcon(.dotsSixVertical)
                .frame(width: 14, height: 14)
                .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                .help("Drag to reorder")
                .accessibilityHidden(true)
            AppIcon(bundleIdentifier: window.bundleIdentifier, size: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(window.appName).font(.body.weight(.medium))
                Text(window.title.isEmpty ? "Untitled window" : window.title)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if spaceIndex == model.state.activeSpaceIndex && window.id == model.state.focusedWindowID {
                Text("Active").font(.caption).foregroundStyle(.secondary)
            }
            Group {
                let requested = Int((model.state.spaces[spaceIndex].tileWidthFraction(containing: window.id) * 100).rounded())
                let actual = model.actualWidthPercent(for: window)
                Text("\(actual ?? requested)%")
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    .help(actual.map { "Current width: \($0)%. Stagehand remembers the size this app accepts." }
                          ?? "Remembered width: \(requested)%.")
            }
            Menu {
                Button("Focus") { model.focusWindow(window.id, inSpace: spaceIndex) }
                Menu("Move to") {
                    ForEach(model.state.spaces.indices.filter { $0 != spaceIndex }, id: \.self) { index in
                        Button("Space \(index + 1)") {
                            model.moveMembership(windowID: window.id, fromSpaceIndex: spaceIndex,
                                                 toSpaceIndex: index)
                        }
                    }
                }
                Menu("Share with") {
                    ForEach(model.state.spaces.indices.filter { !model.state.spaces[$0].windowIDs.contains(window.id) }, id: \.self) { index in
                        Button("Space \(index + 1)") {
                            model.shareMembership(windowID: window.id, fromSpaceIndex: spaceIndex,
                                                  toSpaceIndex: index)
                        }
                    }
                }
                if model.state.spaces.membershipCount(of: window.id) > 1 {
                    Button("Remove from Space \(spaceIndex + 1)") {
                        model.removeMembership(windowID: window.id, fromSpaceIndex: spaceIndex)
                    }
                }
            } label: {
                PhosphorIcon(.dotsThreeVertical)
                    .foregroundStyle(.white)
                    .frame(width: 16, height: 16)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(!model.isRunning || model.isSuspended)
            .accessibilityLabel("Actions for \(window.appName)")
        }
        .padding(.vertical, 2)
        .draggable(window.id)
        .dropDestination(for: String.self) { draggedIDs, _ in
            // Reordering moves whole tiles, so indices are tile indices.
            guard let draggedID = draggedIDs.first,
                  let destination = model.state.spaces[spaceIndex].tileIndex(of: window.id),
                  model.state.spaces[spaceIndex].windowIDs.contains(draggedID) else { return false }
            model.reorderWindow(windowID: draggedID, toIndex: destination, spaceIndex: spaceIndex)
            return true
        }
        .accessibilityAction(named: "Move earlier") {
            guard let index = model.state.spaces[spaceIndex].tileIndex(of: window.id) else { return }
            model.reorderWindow(windowID: window.id, toIndex: index - 1, spaceIndex: spaceIndex)
        }
        .accessibilityAction(named: "Move later") {
            guard let index = model.state.spaces[spaceIndex].tileIndex(of: window.id) else { return }
            model.reorderWindow(windowID: window.id, toIndex: index + 1, spaceIndex: spaceIndex)
        }
    }
}
