import AppKit
import SwiftUI
import StagehandCore
import StagehandPlatform

struct SettingsView: View {
    @ObservedObject var model: StagehandModel
    let showOnboarding: () -> Void
    @Environment(\.windowCornerRadius) private var windowCornerRadius
    let expandAboutDetails: Bool
    @State private var page: SettingsPage
    @State var gapInput: Double
    @State var paneGapInput: Double
    @State var selectedSpaceIndex: Int
    @State var shortcutPage = ShortcutPage.navigation
    @State var shortcutError: String?
    @State var launchAtLoginError: String?
    @State var expandedShortcutGroup: ShortcutBinding.Group?
    @State var showingGestureHelp = false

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
            .padding(.top, 37)
            .frame(width: 216)
            .stagehandGlass(cornerRadius: max(0, windowCornerRadius - StagehandStyle.insetPanelMargin))
            .padding(StagehandStyle.insetPanelMargin)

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
        .frame(minWidth: SettingsWindow.minimumContentSize.width, maxWidth: .infinity,
               minHeight: SettingsWindow.minimumContentSize.height, maxHeight: .infinity)
        .stagehandSurface(cornerRadius: windowCornerRadius)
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
                IconTile(symbol: item.icon, color: item.color)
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
                RoundedRectangle(cornerRadius: StagehandStyle.Corner.card, style: .continuous)
                    .fill(item == page ? StagehandStyle.selectedFill : Color.clear)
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
}
