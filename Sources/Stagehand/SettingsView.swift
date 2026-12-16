import AppKit
import Carbon
import SwiftUI
import StagehandCore
import StagehandPlatform

enum SettingsPage: String, CaseIterable, Identifiable {
    case general = "General"
    case windows = "Windows"
    case shortcuts = "Shortcuts"
    case about = "About"

    var id: Self { self }

    var icon: PhosphorIconName {
        switch self {
        case .general: .gearSix
        case .windows: .cardsThree
        case .shortcuts: .keyboard
        case .about: .info
        }
    }

    var color: Color {
        switch self {
        case .general: .gray
        case .windows: .blue
        case .shortcuts: .indigo
        case .about: .gray
        }
    }
}

private enum ShortcutPage: String, CaseIterable, Identifiable {
    case navigation = "Navigation"
    case arrange = "Layout"
    case spaces = "Spaces"
    case stagehand = "Stagehand"

    var id: Self { self }
}

struct SettingsView: View {
    @ObservedObject var model: StagehandModel
    let showOnboarding: () -> Void
    let expandAboutDetails: Bool
    @Environment(\.controlActiveState) private var controlActiveState
    @State private var page: SettingsPage
    @State private var gapInput: Double
    @State private var paneGapInput: Double
    @State private var selectedSpaceIndex: Int
    @State private var shortcutPage = ShortcutPage.navigation
    @State private var shortcutError: String?
    @State private var launchAtLoginError: String?
    @State private var expandedShortcutGroup: ShortcutBinding.Group?
    @State private var showingGestureHelp = false

    init(
        model: StagehandModel,
        initialTab: SettingsPage = .general,
        showOnboarding: @escaping () -> Void = {},
        expandAboutDetails: Bool = false
    ) {
        self.model = model
        self.showOnboarding = showOnboarding
        self.expandAboutDetails = expandAboutDetails
        _page = State(initialValue: initialTab)
        _gapInput = State(initialValue: GapInput.clamped(model.gap))
        _paneGapInput = State(initialValue: GapInput.clamped(model.paneGap, to: GapInput.paneGapBounds))
        _selectedSpaceIndex = State(initialValue: model.state.activeSpaceIndex)
    }

    var body: some View {
        HStack(spacing: 0) {
            List {
                sidebarRow(.general)
                Section("Settings") {
                    sidebarRow(.windows)
                    sidebarRow(.shortcuts)
                }
                Section("Stagehand") {
                    sidebarRow(.about)
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .padding(.top, 45)
            .frame(width: 224)
            .background(Color.clear)

            Color.white.opacity(0.08)
                .frame(width: 1)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    SettingsPageHeader(page: page)
                    switch page {
                    case .general: general
                    case .windows: windows
                    case .shortcuts: shortcuts
                    case .about: about
                    }
                }
                .padding(16)
                .frame(maxWidth: 620, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(minWidth: 700, maxWidth: .infinity, minHeight: 620, maxHeight: .infinity)
        .background {
            ZStack {
                Rectangle().fill(.thickMaterial)
                if controlActiveState == .inactive {
                    Color.black.opacity(0.64)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: SettingsWindow.cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: SettingsWindow.cornerRadius, style: .continuous)
                .stroke(Color.white.opacity(0.12), lineWidth: 1)
        }
        .ignoresSafeArea(.container, edges: .top)
        .tint(.blue)
        // Settings stays alive while hidden and other controls can change the gap.
        // Sync at the root so the Windows page never shows, then re-commits, a stale value.
        .onChange(of: model.gap) { _, value in
            gapInput = GapInput.clamped(value)
        }
        .onChange(of: model.paneGap) { _, value in
            paneGapInput = GapInput.clamped(value, to: GapInput.paneGapBounds)
        }
        .alert("Shortcut unavailable", isPresented: Binding(
            get: { shortcutError != nil },
            set: { if !$0 { shortcutError = nil } }
        )) {
            Button("OK") { shortcutError = nil }
        } message: {
            Text(shortcutError ?? "")
        }
        .alert("Launch at login unavailable", isPresented: Binding(
            get: { launchAtLoginError != nil },
            set: { if !$0 { launchAtLoginError = nil } }
        )) {
            Button("OK") { launchAtLoginError = nil }
        } message: {
            Text(launchAtLoginError ?? "")
        }
    }

    private func sidebarRow(_ item: SettingsPage) -> some View {
        Button { page = item } label: {
            HStack(spacing: 10) {
                SettingsSidebarIcon(symbol: item.icon, color: item.color)
                Text(item.rawValue)
                Spacer(minLength: 0)
                if item == .general, model.warning != nil || !model.inputIssues.isEmpty {
                    PhosphorIcon(.warningCircle)
                        .frame(width: 14, height: 14)
                        .foregroundStyle(.orange)
                        .accessibilityLabel("Needs attention")
                }
            }
            .padding(.vertical, 8)
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(item == page ? Color.white.opacity(0.08) : Color.clear)
                    .padding(.leading, -8)
                    .padding(.trailing, -4)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(item == page ? .isSelected : [])
        .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 0))
        .listRowBackground(Color.clear)
    }

    private var general: some View {
        Group {
            SettingsSection(nil) {
                SettingsCard {
                    SettingsRow("Launch at login") {
                        Toggle("Launch at login", isOn: Binding(
                            get: { model.launchAtLoginEnabled },
                            set: { enabled in
                                do {
                                    try model.setLaunchAtLoginEnabled(enabled)
                                } catch {
                                    launchAtLoginError = "Stagehand couldn't update this setting. \(error.localizedDescription)"
                                }
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }

                    Divider()

                    SettingsRow {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Stagehand")
                            StatusLabel(
                                title: model.isSuspended ? "Waiting for managed desktop" : model.isRunning ? "Running" : "Paused",
                                color: model.isSuspended ? .orange : model.isRunning ? .green : .secondary
                            )
                        }
                    } trailing: {
                        Toggle("Stagehand", isOn: Binding(
                            get: { model.isRunning },
                            set: { enabled in
                                if enabled {
                                    if model.accessibilityGranted { model.start() }
                                    else { model.requestAccessibility() }
                                } else {
                                    model.pause()
                                }
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }

                    Divider()

                    SettingsRow {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Accessibility")
                            StatusLabel(
                                title: model.accessibilityGranted ? "Granted" : "Required",
                                color: model.accessibilityGranted ? .green : .orange
                            )
                        }
                    } trailing: {
                        Button(model.accessibilityGranted ? "Open System Settings…" : "Allow…") {
                            if model.accessibilityGranted {
                                openSettingsPane("com.apple.preference.security?Privacy_Accessibility")
                            } else {
                                model.requestAccessibility()
                            }
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.roundedRectangle(radius: 8))
                        .controlSize(.regular)
                        .tint(.white)
                    }
                }
            } footer: {
                if model.launchAtLoginRequiresApproval {
                    Text("Allow Stagehand in System Settings > General > Login Items.")
                }
            }

            SettingsSection("File explorer") {
                SettingsCard {
                    SettingsRow("Bottom-left hot corner") {
                        Toggle("Bottom-left hot corner", isOn: $model.fileExplorerHotCornerEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    Divider()
                    SettingsRow("Require notch hover") {
                        Toggle("Require notch hover", isOn: $model.fileExplorerRequiresNotchHover)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                }
            } footer: {
                Text("When hover is required, use the shortcut with the pointer at the top center of the display. The ⌃⌥ bottom-left hot corner works independently.")
            }

            SettingsSection("Gestures") {
                SettingsCard {
                    SettingsRow {
                        HStack(spacing: 6) {
                            Text("Gesture navigation")
                            Button {
                                showingGestureHelp = true
                            } label: {
                                PhosphorIcon(.info)
                                    .frame(width: 13, height: 13)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 20, height: 20)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Gesture navigation help")
                            .help("Gesture navigation help")
                            .popover(isPresented: $showingGestureHelp, arrowEdge: .bottom) {
                                Text("Three-finger swipes move between windows and spaces. Set macOS trackpad gestures to four fingers, and Swipe between pages to two fingers or off, to avoid conflicts.")
                                    .frame(width: 280, alignment: .leading)
                                    .padding(12)
                            }
                        }
                    } trailing: {
                        Toggle("Gesture navigation", isOn: $model.gesturesEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    Divider()
                    SettingsRow("Arrow shortcut swipes") {
                        Toggle("Arrow shortcut swipes", isOn: $model.shortcutSwipesEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .help("A three-finger swipe triggers an enabled arrow shortcut. The direction is set below.")
                    }
                    Divider()
                    SettingsRow("Reverse shortcut swipe direction") {
                        Toggle("Reverse shortcut swipe direction", isOn: $model.reverseShortcutSwipeDirection)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .disabled(!model.shortcutSwipesEnabled)
                            .help("When on, swiping left acts like the right arrow, and swiping up acts like the down arrow. Turn off to match the arrow direction.")
                    }
                    Divider()
                    SettingsRow("Trackpad settings") {
                        Button("Open…") { openSettingsPane("com.apple.Trackpad-Settings.extension") }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.roundedRectangle(radius: 8))
                            .controlSize(.regular)
                            .tint(.white)
                    }
                }
            }

            if model.warning != nil || !model.inputIssues.isEmpty {
                SettingsSection("Needs attention") {
                    SettingsCard {
                        if let warning = model.warning {
                            warningRow(warning, dismissible: true)
                        }
                        ForEach(Array(model.inputIssues.enumerated()), id: \.offset) { index, issue in
                            if model.warning != nil || index > 0 { Divider() }
                            warningRow(issue, dismissible: false)
                        }
                    }
                }
            }

            SettingsSection("Diagnostics") {
                SettingsCard {
                    SettingsRow("Diagnostic logging") {
                        Toggle("Diagnostic logging", isOn: $model.diagnosticLoggingEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    Divider()
                    HStack(spacing: 0) {
                        SettingsActionButton("Show in Finder") { model.revealDiagnosticLog() }
                            .disabled(!model.diagnosticLoggingEnabled)
                        Divider()
                        SettingsActionButton("Clear Log", role: .destructive) { model.clearDiagnosticLog() }
                            .foregroundStyle(.red)
                    }
                    .frame(height: 40)
                }
            }
        }
    }

    private func warningRow(_ message: String, dismissible: Bool) -> some View {
        SettingsRow {
            HStack(spacing: 7) {
                PhosphorIcon(.warning)
                    .frame(width: 16, height: 16)
                Text(message)
            }
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        } trailing: {
            if dismissible {
                Button { model.dismissWarning() } label: {
                    PhosphorIcon(.xCircle)
                        .frame(width: 12, height: 12)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss warning")
            }
        }
    }

    private var windows: some View {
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

    private var shortcuts: some View {
        SettingsSection("Keyboard shortcuts") {
            VStack(spacing: 12) {
                Picker("Shortcut category", selection: $shortcutPage) {
                    ForEach(ShortcutPage.allCases) { page in
                        Text(page.rawValue).tag(page)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .accessibilityLabel("Shortcut category")

                SettingsCard {
                    switch shortcutPage {
                    case .navigation:
                        shortcutRows(groups: [.windowNavigation, .spaceNavigation])
                    case .arrange:
                        shortcutRows(groups: [.windowOrder, .tileLayout, .windowSize])
                    case .spaces:
                        spaceShortcutGroup("Switch spaces", group: .spaceSwitching)
                        Divider()
                        spaceShortcutGroup("Share current window", group: .spaceSharing)
                        Divider()
                        spaceShortcutGroup("Move current window", group: .spaceMoving)
                        Divider()
                        shortcutRows(groups: [.displayMoving])
                    case .stagehand:
                        shortcutRows(groups: [.stagehand])
                    }
                }
            }
        }
    }

    /// The rows of each group in turn, so a binding added later still sits with its group.
    private func shortcutRows(groups: [ShortcutBinding.Group]) -> some View {
        let bindings = groups.flatMap { group in model.shortcutBindings.filter { $0.group == group } }
        return Group {
            ForEach(Array(bindings.enumerated()), id: \.element.id) { index, binding in
                if index > 0 { Divider() }
                shortcutRow(binding)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 42)
            }
        }
    }

    private func spaceShortcutGroup(_ title: String, group: ShortcutBinding.Group) -> some View {
        let bindings = model.shortcutBindings.filter { $0.group == group }
        let isExpanded = expandedShortcutGroup == group
        return VStack(spacing: 0) {
            Button {
                expandedShortcutGroup = isExpanded ? nil : group
            } label: {
                HStack(spacing: 8) {
                    PhosphorIcon(.caretRight)
                        .frame(width: 11, height: 11)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .accessibilityHidden(true)
                    Text(title)
                    Spacer()
                    Text("\(bindings.count) shortcuts")
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 42)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")

            if isExpanded {
                VStack(spacing: 0) {
                    Divider()
                    ForEach(Array(bindings.enumerated()), id: \.element.id) { index, binding in
                        if index > 0 { Divider() }
                        shortcutRow(binding)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 42)
                    }
                }
            }
        }
    }

    private func shortcutRow(_ binding: ShortcutBinding) -> some View {
        HStack(spacing: 10) {
            Toggle(binding.title, isOn: Binding(
                get: { binding.isEnabled },
                set: { enabled in
                    shortcutError = model.setShortcutEnabled(id: binding.id, enabled: enabled)
                }
            ))
            .toggleStyle(.checkbox)
            Spacer(minLength: 8)
            ShortcutRecorder(
                title: binding.title,
                label: binding.label,
                onRecord: { key, modifiers, keyLabel in
                    shortcutError = model.setShortcut(
                        id: binding.id,
                        key: key,
                        modifiers: modifiers,
                        keyLabel: keyLabel
                    )
                },
                onRecordingChange: model.setShortcutRecording
            )
            .frame(width: 104, height: 24)
            ZStack {
                if !binding.isDefault {
                    let defaultLabel = ShortcutBinding.defaultBinding(id: binding.id)?.label ?? "its default"
                    Button {
                        model.resetShortcut(id: binding.id)
                    } label: {
                        PhosphorIcon(.arrowCounterClockwise)
                            .frame(width: 14, height: 14)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .help("Reset \(binding.title) to \(defaultLabel)")
                    .accessibilityLabel("Reset \(binding.title) to default")
                }
            }
            .frame(width: 24)
        }
    }

    private var about: some View {
        Group {
            SettingsCard {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 58, height: 58)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Stagehand")
                            .font(.title3.weight(.semibold))
                        Text("A trackpad-first window manager")
                            .foregroundStyle(.secondary)
                        Text("Version \(appVersion)")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer()
                }
                .padding(16)
            }

            SettingsSection("How Stagehand works") {
                SettingsCard {
                    SettingsDisclosureRow("Typing protection", initiallyExpanded: expandAboutDetails) {
                        Text("While switching windows, Stagehand briefly buffers keystrokes until the new window has focus. It never writes them to disk or includes them in logs.")
                    }

                    Divider()

                    SettingsDisclosureRow("Current limits", initiallyExpanded: expandAboutDetails) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Stagehand manages standard windows on each display, on the macOS desktop each one showed at Start. Each display needs a free left or right edge; when one has displays on both sides, Stagehand manages the built-in display alone. It ignores full-screen windows.")
                            Text("Pause or quit Stagehand to restore each window to the position and size captured at startup.")
                        }
                    }
                }
            }

            SettingsSection("Onboarding") {
                SettingsCard {
                    SettingsRow("Run onboarding again") {
                        Button("Open…", action: showOnboarding)
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.roundedRectangle(radius: 8))
                            .controlSize(.regular)
                            .tint(.white)
                    }
                }
            }
        }
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
    }

    private func openSettingsPane(_ pane: String) {
        guard let url = URL(string: "x-apple.systempreferences:\(pane)") else { return }
        NSWorkspace.shared.open(url)
    }
}

private struct SettingsPageHeader: View {
    let page: SettingsPage

    var body: some View {
        HStack(spacing: 8) {
            SettingsSidebarIcon(symbol: page.icon, color: page.color)
            Text(page.rawValue)
                .font(.title2.weight(.semibold))
        }
    }
}

private struct SettingsSection<Content: View, Footer: View>: View {
    let title: String?
    @ViewBuilder let content: Content
    @ViewBuilder let footer: Footer

    init(
        _ title: String?,
        @ViewBuilder content: () -> Content,
        @ViewBuilder footer: () -> Footer
    ) {
        self.title = title
        self.content = content()
        self.footer = footer()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 8)
            }
            content
            footer
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
        }
    }
}

private extension SettingsSection where Footer == EmptyView {
    init(_ title: String?, @ViewBuilder content: () -> Content) {
        self.init(title, content: content) { EmptyView() }
    }
}

/// A rounded group of rows, shared by Settings and Quick Controls.
struct SettingsCard<Content: View>: View {
    @ViewBuilder let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            content
        }
        .background(Color.white.opacity(0.05))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        }
    }
}

private struct SettingsRow<Content: View, Trailing: View>: View {
    @ViewBuilder let content: Content
    @ViewBuilder let trailing: Trailing

    init(@ViewBuilder content: () -> Content, @ViewBuilder trailing: () -> Trailing) {
        self.content = content()
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 12) {
            content
            Spacer(minLength: 12)
            trailing
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .frame(minHeight: 42)
    }
}

private extension SettingsRow where Content == Text {
    init(_ title: String, @ViewBuilder trailing: () -> Trailing) {
        self.init { Text(title) } trailing: { trailing() }
    }
}

private struct SettingsActionButton: View {
    let title: String
    let role: ButtonRole?
    let action: () -> Void

    init(_ title: String, role: ButtonRole? = nil, action: @escaping () -> Void) {
        self.title = title
        self.role = role
        self.action = action
    }

    var body: some View {
        Button(role: role, action: action) {
            Text(title)
                .font(.body.weight(.medium))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct SettingsDisclosureRow<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isExpanded: Bool

    init(
        _ title: String,
        initiallyExpanded: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.content = content()
        _isExpanded = State(initialValue: initiallyExpanded)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .timingCurve(0.23, 1, 0.32, 1, duration: 0.18)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    PhosphorIcon(.caretRight)
                        .frame(width: 11, height: 11)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    Text(title)
                        .font(.body.weight(.medium))
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")

            if isExpanded {
                content
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 20)
                    .padding(.trailing, 4)
                    .padding(.bottom, 14)
                    .transition(.opacity)
            }
        }
        .clipped()
        .padding(.horizontal, 12)
    }
}

private struct StatusLabel: View {
    let title: String
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(title)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

private struct SettingsSidebarIcon: View {
    let symbol: PhosphorIconName
    let color: Color

    var body: some View {
        PhosphorIcon(symbol)
            .foregroundStyle(.white)
            .frame(width: 14, height: 14)
            .frame(width: 22, height: 22)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .accessibilityHidden(true)
    }
}

private struct ShortcutRecorder: NSViewRepresentable {
    let title: String
    let label: String
    let onRecord: (UInt32, UInt32, String) -> Void
    let onRecordingChange: (Bool) -> Void

    func makeNSView(context: Context) -> ShortcutRecorderButton {
        let button = ShortcutRecorderButton()
        button.update(actionTitle: title, label: label, onRecord: onRecord, onRecordingChange: onRecordingChange)
        return button
    }

    func updateNSView(_ button: ShortcutRecorderButton, context: Context) {
        button.update(actionTitle: title, label: label, onRecord: onRecord, onRecordingChange: onRecordingChange)
    }

    static func dismantleNSView(_ button: ShortcutRecorderButton, coordinator: ()) {
        button.stopRecording()
    }
}

final class ShortcutRecorderButton: NSButton {
    private static weak var activeRecorder: ShortcutRecorderButton?

    private var bindingLabel = ""
    private var monitor: Any?
    private var cancellationObservers: [NSObjectProtocol] = []
    private var onRecord: ((UInt32, UInt32, String) -> Void)?
    private var onRecordingChange: ((Bool) -> Void)?
    private(set) var isRecording = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        bezelStyle = .rounded
        controlSize = .small
        font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        target = self
        action = #selector(toggleRecording)
        setButtonType(.momentaryPushIn)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(
        actionTitle: String,
        label: String,
        onRecord: @escaping (UInt32, UInt32, String) -> Void,
        onRecordingChange: @escaping (Bool) -> Void
    ) {
        setAccessibilityLabel("Record shortcut for \(actionTitle)")
        bindingLabel = label
        self.onRecord = onRecord
        self.onRecordingChange = onRecordingChange
        if !isRecording { updatePrompt() }
    }

    private func updatePrompt() {
        title = isRecording ? "Press shortcut" : bindingLabel
        setAccessibilityValue(title)
        setAccessibilityHelp(isRecording ? "Press Escape to cancel." : nil)
    }

    @objc private func toggleRecording() {
        if isRecording {
            stopRecording()
            return
        }
        Self.activeRecorder?.stopRecording()
        Self.activeRecorder = self
        isRecording = true
        updatePrompt()
        onRecordingChange?(true)
        window?.makeFirstResponder(self)
        if let window {
            cancellationObservers.append(NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.stopRecording() }
            })
        }
        cancellationObservers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: NSApp,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopRecording() }
        })
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isRecording else { return event }
            self.record(event)
            return nil
        }
    }

    func stopRecording() {
        guard isRecording else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        for observer in cancellationObservers { NotificationCenter.default.removeObserver(observer) }
        cancellationObservers.removeAll()
        monitor = nil
        isRecording = false
        if Self.activeRecorder === self { Self.activeRecorder = nil }
        updatePrompt()
        onRecordingChange?(false)
    }

    private func record(_ event: NSEvent) {
        // NSEvent's device-independent modifier bits match CGEventFlags.
        let modifiers = ShortcutBinding.carbonModifiers(
            for: CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))
        )
        // Caps Lock is a recordable modifier, but it must not turn Esc into a shortcut.
        if event.keyCode == UInt16(kVK_Escape), modifiers & ~UInt32(alphaLock) == 0 {
            stopRecording()
            return
        }
        onRecord?(UInt32(event.keyCode), modifiers, Self.keyLabel(for: event))
        stopRecording()
    }

    private static func keyLabel(for event: NSEvent) -> String {
        let functionKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8,
                            kVK_F9, kVK_F10, kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15,
                            kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]
        if let index = functionKeys.firstIndex(of: Int(event.keyCode)) { return "F\(index + 1)" }
        switch Int(event.keyCode) {
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_Escape: return "esc"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Space: return "space"
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_Home: return "home"
        case kVK_End: return "end"
        case kVK_PageUp: return "page up"
        case kVK_PageDown: return "page down"
        case kVK_ANSI_Equal where event.modifierFlags.contains(.shift): return "+"
        default:
            let characters = event.charactersIgnoringModifiers?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let characters, !characters.isEmpty { return characters.uppercased() }
            return "key \(event.keyCode)"
        }
    }
}

enum RGBHexColor {
    static func parse(_ text: String) -> NSColor? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        // UInt32(_:radix:) also accepts a sign, so "+FFFFF" would parse.
        guard digits.count == 6, digits.allSatisfy(\.isHexDigit),
              let value = UInt32(digits, radix: 16) else { return nil }
        return NSColor(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }

    static func format(_ color: NSColor) -> String {
        guard let color = color.usingColorSpace(.sRGB) else { return "#000000" }
        let red = Int((color.redComponent * 255).rounded())
        let green = Int((color.greenComponent * 255).rounded())
        let blue = Int((color.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", red, green, blue)
    }
}

struct HexColorInput: NSViewRepresentable {
    let color: NSColor
    let onCommit: (NSColor) -> Void

    func makeNSView(context: Context) -> HexColorTextField {
        HexColorTextField(color: color, onCommit: onCommit)
    }

    func updateNSView(_ field: HexColorTextField, context: Context) {
        field.onCommit = onCommit
        field.update(color: color)
    }
}

final class HexColorTextField: InsetTextField, NSTextFieldDelegate {
    var onCommit: (NSColor) -> Void
    private var committedColor: NSColor
    private var outsideClickMonitor: Any?

    init(color: NSColor, onCommit: @escaping (NSColor) -> Void) {
        committedColor = color
        self.onCommit = onCommit
        super.init(frame: .zero)
        delegate = self
        font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        placeholderString = "#RRGGBB"
        setAccessibilityLabel("Space color as a hexadecimal value")
        display(color)
    }

    // periphery:ignore:parameters coder - AppKit requires this initializer; it is never used.
    required init?(coder: NSCoder) { return nil }

    isolated deinit {
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        NotificationCenter.default.removeObserver(self)
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { monitorOutsideClicks() }
        return accepted
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window { stopMonitoringOutsideClicks() }
        super.viewWillMove(toWindow: newWindow)
    }

    func controlTextDidBeginEditing(_ notification: Notification) {
        monitorOutsideClicks()
        layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.8).cgColor
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        stopMonitoringOutsideClicks()
        layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.1).cgColor
        commit(text: stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard commandSelector == #selector(NSResponder.insertNewline(_:)) else { return false }
        commit(text: textView.string, editor: textView)
        window?.makeFirstResponder(nil)
        return true
    }

    func update(color: NSColor) {
        let formatted = RGBHexColor.format(color)
        guard formatted != RGBHexColor.format(committedColor) else { return }
        committedColor = color
        if currentEditor() == nil { display(color) }
    }

    private func monitorOutsideClicks() {
        guard outsideClickMonitor == nil, let window else { return }
        NotificationCenter.default.addObserver(
            self, selector: #selector(editingWindowResignedKey),
            name: NSWindow.didResignKeyNotification, object: window
        )
        outsideClickMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            guard let self, let window = self.window, self.currentEditor() != nil else { return event }
            let isInside = event.window === window
                && self.bounds.contains(self.convert(event.locationInWindow, from: nil))
            if !isInside { window.makeFirstResponder(nil) }
            return event
        }
    }

    private func stopMonitoringOutsideClicks() {
        guard let outsideClickMonitor else { return }
        NSEvent.removeMonitor(outsideClickMonitor)
        self.outsideClickMonitor = nil
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
    }

    @objc private func editingWindowResignedKey() {
        guard currentEditor() != nil else { return }
        window?.makeFirstResponder(nil)
    }

    private func commit(text: String, editor: NSTextView? = nil) {
        guard let parsed = RGBHexColor.parse(text) else {
            display(committedColor, editor: editor)
            return
        }
        let changed = RGBHexColor.format(parsed) != RGBHexColor.format(committedColor)
        committedColor = parsed
        display(parsed, editor: editor)
        if changed { onCommit(parsed) }
    }

    private func display(_ color: NSColor, editor: NSTextView? = nil) {
        let text = RGBHexColor.format(color)
        stringValue = text
        if let editor {
            editor.string = text
            editor.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
        }
    }
}

/// A space color picker whose live border follows the color panel while the
/// UserDefaults write and model republish wait until the drag settles.
struct SpaceColorPicker: View {
    static let saveDelay: Duration = .milliseconds(250)

    let title: String
    let model: StagehandModel
    let spaceIndex: Int
    let color: NSColor
    @State private var draft: NSColor?
    @State private var saveTask: Task<Void, Never>?

    init(_ title: String, model: StagehandModel, spaceIndex: Int, color: NSColor) {
        self.title = title
        self.model = model
        self.spaceIndex = spaceIndex
        self.color = color
    }

    var body: some View {
        ForegroundColorPicker(title, selection: Binding(
            get: { Color(nsColor: draft ?? color) },
            set: { colorChanged(NSColor($0)) }
        ))
    }

    private func colorChanged(_ newColor: NSColor) {
        draft = newColor
        // NSColorPanel sends a change for every pointer move. Show it on the border
        // at once, and persist once the changes stop; the final value is the same
        // one setFocusBorderColor would have stored on every step.
        if spaceIndex == model.state.activeSpaceIndex,
           let normalized = StagehandModel.normalizedColor(newColor, alpha: BorderView.defaultColor.alphaComponent) {
            model.overlays.setBorderColor(normalized)
        }
        saveTask?.cancel()
        let model = model
        let spaceIndex = spaceIndex
        saveTask = Task { @MainActor in
            try? await Task.sleep(for: Self.saveDelay)
            guard !Task.isCancelled else { return }
            model.setFocusBorderColor(newColor, forSpace: spaceIndex)
            draft = nil
            saveTask = nil
        }
    }
}

struct ForegroundColorPicker: View {
    let title: String
    @Binding var selection: Color

    init(_ title: String, selection: Binding<Color>) {
        self.title = title
        _selection = selection
    }

    var body: some View {
        ColorPicker(title, selection: $selection, supportsOpacity: false)
            .labelsHidden()
            .simultaneousGesture(TapGesture().onEnded {
                NSApp.keyWindow?.makeFirstResponder(nil)
                NSApp.activate()
                DispatchQueue.main.async {
                    NSColorPanel.shared.makeKeyAndOrderFront(nil)
                }
            })
    }
}
