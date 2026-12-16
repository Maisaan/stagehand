import StagehandPlatform
import SwiftUI

struct NavigationHUD: View {
    @ObservedObject var model: NavigationHUDModel
    @Namespace private var selection

    var body: some View {
        Group {
            if let warning = model.warning {
                HStack(alignment: .center, spacing: 11) {
                    IconTile(symbol: model.warningIsNotice ? .info : .warning,
                             color: model.warningIsNotice ? .blue : .orange)
                    Text(warning).font(.system(size: 12)).foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(18)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            } else {
                navigation
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(AppBarSurface(attachedToNotch: model.attachedToNotch))
        .environment(\.colorScheme, .dark)
    }

    private var navigation: some View {
        let appBarColor = Color(nsColor: model.appBarColor)
        return VStack(spacing: 6) {
            HStack(spacing: 8) {
                Button(action: model.toggleSpaces) {
                    SpaceChip(number: model.space, color: model.appBarColor, side: 24)
                        .frame(height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ResponsiveButtonStyle(
                    reduceMotion: model.reduceMotion,
                    configuration: model.interfaceAnimationConfiguration
                ))
                .help(model.showingSpaces ? "Show windows" : "Choose a space")
                .accessibilityLabel(model.showingSpaces ? "Show windows in Space \(model.space)" : "Choose a space, currently Space \(model.space)")
                Rectangle().fill(.white.opacity(0.15)).frame(width: 1, height: 18)
                if model.showingSpaces {
                    spacePicker
                } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(model.tiles) { tile in
                                if tile.windows.count == 1, let window = tile.windows.first {
                                    windowButton(window, appBarColor: appBarColor)
                                } else {
                                    // A multi-pane tile: its windows side by side on one shared
                                    // backing, each still its own button.
                                    HStack(spacing: 0) {
                                        ForEach(tile.windows) { window in
                                            windowButton(window, appBarColor: appBarColor)
                                        }
                                    }
                                    .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 11))
                                    .accessibilityElement(children: .contain)
                                    .accessibilityLabel("Tile of \(tile.windows.count) windows")
                                }
                            }
                        }
                        .frame(minWidth: 1)
                        .animation(
                            model.reduceMotion || !model.animatesFocusIndicator
                                ? nil
                                : model.animationConfiguration.curve.animation(
                                    duration: model.animationConfiguration.duration
                                ),
                            value: model.focusedID
                        )
                    }
                    .onChange(of: model.focusedID, initial: true) { _, id in
                        if let id { proxy.scrollTo(id, anchor: .center) }
                    }
                    .onChange(of: model.windows.map(\.id)) { _, _ in
                        if let id = model.focusedID { proxy.scrollTo(id, anchor: .center) }
                    }
                }
                .frame(height: 32)
                }
            }
            if !model.showingSpaces {
                Text(model.focusedWindowLabel)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.8))
                .lineLimit(1)
                .truncationMode(.tail)
                .contentTransition(.opacity)
                .animation(
                    model.reduceMotion || !model.animatesFocusIndicator
                        ? nil
                        : RibbonAnimationCurve.ease.animation(
                            duration: model.interfaceAnimationConfiguration.feedbackDuration
                        ),
                    value: model.focusedWindowLabel
                )
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func windowButton(_ window: WindowRecord, appBarColor: Color) -> some View {
        Button { model.selectWindow(id: window.id) } label: {
            AppIcon(bundleIdentifier: window.bundleIdentifier, size: 24)
            .padding(4)
            .background {
                if window.id == model.focusedID {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(appBarColor.opacity(0.25))
                        .overlay { RoundedRectangle(cornerRadius: 10).stroke(appBarColor.opacity(0.8), lineWidth: 1) }
                        .matchedGeometryEffect(id: "selection", in: selection)
                        .transition(.identity)
                }
            }
        }
        .buttonStyle(ResponsiveButtonStyle(
            reduceMotion: model.reduceMotion,
            configuration: model.interfaceAnimationConfiguration
        ))
        .help(window.title.isEmpty ? window.appName : "\(window.appName): \(window.title)")
        .accessibilityLabel("Focus \(window.appName)\(window.title.isEmpty ? "" : ", \(window.title)")")
        .contextMenu {
            let destinations = model.shareDestinations(for: window.id)
            if !destinations.isEmpty {
                Menu("Share with") {
                    ForEach(destinations, id: \.self) { index in
                        Button("Space \(index + 1)") {
                            model.shareWindow(id: window.id, withSpace: index)
                        }
                    }
                }
            }
            if model.canRemoveFromCurrentSpace(windowID: window.id) {
                Button("Remove from Space \(model.space)") {
                    model.removeWindowFromCurrentSpace(id: window.id)
                }
            }
        }
        .id(window.id)
    }

    private var spacePicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(model.availableSpaceIndices, id: \.self) { index in
                    Button { model.selectSpace(index: index) } label: {
                        Group {
                            if index + 1 == model.space {
                                SpaceChip(number: index + 1, color: model.appBarColor, side: 32)
                            } else {
                                Text("\(index + 1)")
                                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                                    .foregroundStyle(.white.opacity(0.7))
                                    .frame(width: 32, height: 32)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(ResponsiveButtonStyle(
                        reduceMotion: model.reduceMotion,
                        configuration: model.interfaceAnimationConfiguration
                    ))
                    .accessibilityLabel("Go to space \(index + 1)")
                }
            }
        }
        .frame(height: 32)
    }
}

/// The black notch bar keeps its flat top against the camera; elsewhere the bar is glass.
private struct AppBarSurface: ViewModifier {
    let attachedToNotch: Bool

    func body(content: Content) -> some View {
        if attachedToNotch {
            content.background(Color.black, in: UnevenRoundedRectangle(
                bottomLeadingRadius: 15, bottomTrailingRadius: 15, style: .continuous))
        } else {
            content.stagehandGlass(cornerRadius: StagehandStyle.Corner.panel)
        }
    }
}
