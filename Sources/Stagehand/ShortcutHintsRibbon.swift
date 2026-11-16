import AppKit
import SwiftUI
import StagehandPlatform

/// One line in the shortcut ribbon: modifiers, keys, and what they do.
struct ShortcutHint: Equatable, Identifiable {
    let title: String
    let modifiers: String
    let keys: [String]
    var id: String { title + modifiers + keys.joined() }
}

/// A titled group of shortcuts for one kind of task.
struct ShortcutHintSection: Equatable, Identifiable {
    let title: String
    let hints: [ShortcutHint]
    var id: String { title }

    /// The ribbon's sections, built from the current bindings so edited chords show as edited.
    /// Disabled bindings are left out, and a section with nothing enabled disappears.
    static func sections(for bindings: [ShortcutBinding]) -> [Self] {
        let byID = Dictionary(bindings.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func hints(_ title: String, _ ids: [String], collapsingRuns: Bool = false) -> [ShortcutHint] {
            let enabled = ids.compactMap { byID[$0] }.filter(\.isEnabled)
            // A rebound chord may give one entry different modifiers; each gets its own line.
            var groups: [(modifiers: String, bindings: [ShortcutBinding])] = []
            for binding in enabled {
                if let index = groups.firstIndex(where: { $0.modifiers == binding.modifierLabel }) {
                    groups[index].bindings.append(binding)
                } else {
                    groups.append((binding.modifierLabel, [binding]))
                }
            }
            return groups.map { group in
                let keys = collapsingRuns && group.bindings.count > 3
                    ? ["\(group.bindings[0].keyLabel)–\(group.bindings[group.bindings.count - 1].keyLabel)"]
                    : group.bindings.map(\.keyLabel)
                return ShortcutHint(title: title, modifiers: group.modifiers, keys: keys)
            }
        }
        let spaces = (1...9).map(String.init)
        let sections = [
            Self(title: "Navigate", hints:
                hints("Window", ["focusPrevious", "focusNext"])
                + hints("Pane or space", ["focusPaneAbove", "focusPaneBelow"])
                + hints("Space", ["previousSpace", "nextSpace"])
                + hints("Go to space", spaces.map { "goToSpace.\($0)" }, collapsingRuns: true)),
            Self(title: "Move window", hints:
                hints("Reorder", ["reorderPrevious", "reorderNext"])
                + hints("Move in tile", ["moveWindowLeftInTile", "moveWindowRightInTile"])
                + hints("Up or down", ["moveWindowUpInTile", "moveWindowDownInTile"])
                + hints("Space up or down", ["moveWindowUpSpace", "moveWindowDownSpace"])
                + hints("To space", spaces.map { "moveToSpace.\($0)" }, collapsingRuns: true)
                + hints("Share with", spaces.map { "shareToSpace.\($0)" }, collapsingRuns: true)
                + hints("Space to display", ["moveSpaceToPreviousDisplay", "moveSpaceToNextDisplay"])),
            Self(title: "Tile", hints:
                hints("Layouts", ["layoutSingle", "layoutSideBySide", "layoutStacked", "layoutGrid",
                                  "layoutWideOverTwo"])),
            Self(title: "Size", hints:
                hints("Width", ["shrinkWidth", "growWidth"])
                + hints("Height", ["shrinkHeight", "growHeight"])
                + hints("Next preset", ["nextWidthPreset"])
                + hints("Previous preset", ["previousWidthPreset"])),
            Self(title: "Stagehand", hints:
                hints("Pause", ["togglePause"])
                + hints("Settings", ["showSettings"])
                + hints("Shortcuts", ["toggleShortcutHints"])),
        ]
        return sections.filter { !$0.hints.isEmpty }
    }
}

@MainActor
final class ShortcutHintsModel: ObservableObject {
    @Published var sections: [ShortcutHintSection] = []
    /// Shown under the shortcuts when Arrow shortcut swipes is on.
    @Published var swipeTip: String?

    static func swipeTip(enabled: Bool, reversed: Bool) -> String? {
        guard enabled else { return nil }
        let tip = "Holding the same keys, swipe with three fingers instead of pressing the arrows."
        return reversed ? tip + " Swipe left for →, up for ↓." : tip
    }
}

/// A short list grouped like macOS Settings: a heading over a rounded box per group,
/// faint lines between rows, and each row's chord right-aligned against a key column.
struct ShortcutHintsView: View {
    @ObservedObject var model: ShortcutHintsModel
    static let width: CGFloat = 300
    private static let keyColumnWidth: CGFloat = 50

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(model.sections.enumerated()), id: \.element.id) { index, section in
                Text(section.title.uppercased())
                    .font(.system(size: 10.5, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(.white.opacity(0.45))
                    .padding(.horizontal, 4)
                    .padding(.top, index == 0 ? 0 : 16)
                    .padding(.bottom, 6)
                VStack(spacing: 0) {
                    ForEach(Array(section.hints.enumerated()), id: \.element.id) { row, hint in
                        if row > 0 { Rectangle().fill(.white.opacity(0.06)).frame(height: 1) }
                        hintRow(hint)
                    }
                }
                .padding(.horizontal, 12)
                .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            if let tip = model.swipeTip {
                HStack(alignment: .center, spacing: 10) {
                    TrackpadGlyph()
                    Text(tip)
                        .font(.system(size: 12, weight: .medium))
                        .lineSpacing(2)
                        .foregroundStyle(Color(red: 0.78, green: 0.87, blue: 1).opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(red: 0.5, green: 0.7, blue: 1).opacity(0.1),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.top, 16)
            }
        }
        .padding(14)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.07), in: shape)
        .overlay { shape.stroke(.white.opacity(0.12), lineWidth: 1) }
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Stagehand shortcuts")
    }

    private func hintRow(_ hint: ShortcutHint) -> some View {
        HStack(spacing: 9) {
            Text(hint.title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.88))
            Spacer(minLength: 10)
            Text(hint.modifiers.replacingOccurrences(of: " ", with: ""))
                .font(.system(size: 12, weight: .medium))
                .tracking(2)
                .foregroundStyle(.white.opacity(0.55))
            HStack(spacing: 4) {
                ForEach(hint.keys, id: \.self) { key in
                    Text(key)
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.95))
                        .padding(.horizontal, 6)
                        .frame(minWidth: 22, minHeight: 22)
                        .background(.white.opacity(0.13),
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
            .frame(minWidth: Self.keyColumnWidth, alignment: .trailing)
        }
        .lineLimit(1)
        .frame(height: 34)
    }
}

/// A trackpad outline with three fingertips.
private struct TrackpadGlyph: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .stroke(.white.opacity(0.6), lineWidth: 1.2)
            HStack(alignment: .top, spacing: 1.8) {
                Circle().frame(width: 2.2, height: 2.2).padding(.top, 1.5)
                Circle().frame(width: 2.2, height: 2.2)
                Circle().frame(width: 2.2, height: 2.2).padding(.top, 1.5)
            }
            .foregroundStyle(.white.opacity(0.75))
        }
        .frame(width: 16, height: 14)
        .scaleEffect(1.2)
        .frame(width: 19, height: 17)
    }
}

/// The shortcut ribbon in the bottom-right corner of the focused display. It ignores the
/// pointer and never becomes key, so it cannot take focus or input from the real app.
/// The toggle shortcut shows it for `visibleDuration`; pressing it again while it
/// shows hides it early. The pointer over it holds it open: the panel cannot see the
/// pointer, so a mouse monitor runs while it is visible.
@MainActor
final class ShortcutHintsRibbon {
    static let edgeInset: CGFloat = 12
    static let visibleDuration: Duration = .seconds(4)
    /// How long the ribbon stays after the pointer leaves it, once its time is up.
    static let pointerExitDelay: Duration = .milliseconds(450)
    private(set) var panel: OverlayPanel?
    private var hostingView: NSHostingView<ShortcutHintsView>?
    private let model = ShortcutHintsModel()
    private let configuration = InterfaceAnimationConfiguration.default
    private let reduceMotion: () -> Bool
    /// Measured once per change of content, not on every transition.
    private var contentSize: CGSize?
    private var generation: UInt64 = 0
    private var isExiting = false
    private var dismissTask: Task<Void, Never>?
    private let pointerLocation: () -> CGPoint
    private var mouseMonitors: [Any] = []
    private(set) var pointerInside = false
    /// The timer ran out while the pointer was inside; dismiss when it leaves.
    private var dismissWhenPointerLeaves = false
    var screen: () -> NSScreen? = { NSScreen.screens.first }

    init(reduceMotion: @escaping () -> Bool,
         pointerLocation: @escaping () -> CGPoint = { NSEvent.mouseLocation }) {
        self.reduceMotion = reduceMotion
        self.pointerLocation = pointerLocation
    }

    func setContent(_ bindings: [ShortcutBinding], swipeTip: String?) {
        let sections = ShortcutHintSection.sections(for: bindings)
        guard sections != model.sections || swipeTip != model.swipeTip else { return }
        model.sections = sections
        model.swipeTip = swipeTip
        contentSize = nil
        if isShowing { show() }
    }

    /// Visible and not already fading out.
    var isShowing: Bool { panel?.isVisible == true && !isExiting }

    /// Shows the ribbon, or keeps it up, for another `visibleDuration`.
    func show(for duration: Duration = visibleDuration) {
        present()
        scheduleDismiss(after: duration)
    }

    /// The shortcut hides the ribbon even under the pointer.
    func toggle() {
        if isShowing {
            scheduleDismiss(after: .zero, evenUnderPointer: true)
        } else {
            show()
        }
    }

    func hide() {
        removeMouseMonitors()
        dismissTask?.cancel()
        dismissTask = nil
        generation &+= 1
        isExiting = false
        panel?.orderOut(nil)
        panel?.close()
        // Recreated on the next presentation, on whichever Desktop that happens.
        panel = nil
        hostingView = nil
    }

    private func makePanel() -> OverlayPanel {
        let panel = OverlayPanel(level: .statusBar)
        let hosting = NSHostingView(rootView: ShortcutHintsView(model: model))
        // fittingSize measures the intrinsic size. The container lays the hosting view out
        // by frame, so this size does not resize the panel.
        hosting.sizingOptions = [.intrinsicContentSize]
        panel.contentView = HUDContainerView(hostingView: hosting, anchoredToBottom: true)
        panel.hasShadow = false
        self.panel = panel
        hostingView = hosting
        contentSize = nil
        return panel
    }

    private func present() {
        guard !model.sections.isEmpty, let screen = screen() else { return }
        let panel = self.panel ?? makePanel()
        guard let container = panel.contentView as? HUDContainerView else { return }
        let size: CGSize
        if let contentSize {
            size = contentSize
        } else {
            size = hostingView?.fittingSize ?? .zero
            contentSize = size
        }
        let padding = HUDContainerView.padding
        let visible = screen.visibleFrame
        let width = min(size.width, visible.width - Self.edgeInset * 2)
        let frame = CGRect(x: (visible.maxX - Self.edgeInset - width - padding).rounded(),
                           y: visible.minY + Self.edgeInset - padding,
                           width: width + padding * 2, height: size.height + padding * 2)
        // Successive transitions keep the same frame; skip the synchronous layout then.
        if panel.frame != frame {
            panel.setFrame(frame, display: true)
            container.needsLayout = true
            container.layoutSubtreeIfNeeded()
        }
        let wasVisible = panel.isVisible
        let wasExiting = isExiting
        generation &+= 1
        isExiting = false
        dismissTask?.cancel()
        dismissWhenPointerLeaves = false
        installMouseMonitors()
        if !wasVisible {
            container.setHidden(reduceMotion: reduceMotion(), configuration: configuration)
            panel.orderFrontRegardless()
        }
        if !wasVisible || wasExiting {
            container.transition(visible: true, reduceMotion: reduceMotion(),
                                 duration: configuration.hudEnterDuration, configuration: configuration)
        }
        pointerMoved()
    }

    private func installMouseMonitors() {
        guard mouseMonitors.isEmpty else { return }
        let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.pointerMoved() }
        }) {
            mouseMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: events, handler: { [weak self] event in
            self?.pointerMoved()
            return event
        }) {
            mouseMonitors.append(local)
        }
    }

    private func removeMouseMonitors() {
        mouseMonitors.forEach(NSEvent.removeMonitor)
        mouseMonitors.removeAll()
        pointerInside = false
        dismissWhenPointerLeaves = false
    }

    /// The drawn ribbon, without the transparent padding around it.
    private var contentFrame: CGRect? {
        panel.map { $0.frame.insetBy(dx: HUDContainerView.padding, dy: HUDContainerView.padding) }
    }

    func pointerMoved() {
        let inside = isShowing && contentFrame?.contains(pointerLocation()) == true
        guard inside != pointerInside else { return }
        pointerInside = inside
        if !inside, dismissWhenPointerLeaves {
            dismissWhenPointerLeaves = false
            scheduleDismiss(after: Self.pointerExitDelay)
        }
    }

    private func scheduleDismiss(after delay: Duration, evenUnderPointer: Bool = false) {
        dismissTask?.cancel()
        let generation = generation
        dismissTask = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled, let self, generation == self.generation else { return }
            if !evenUnderPointer, self.pointerInside {
                self.dismissWhenPointerLeaves = true
                return
            }
            guard self.beginDismiss(generation: generation) else { return }
            do { try await Task.sleep(for: .seconds(self.configuration.hudExitDuration)) } catch { return }
            guard !Task.isCancelled else { return }
            self.completeDismiss(generation: generation)
        }
    }

    private func beginDismiss(generation: UInt64) -> Bool {
        guard generation == self.generation, !isExiting, panel?.isVisible == true,
              let container = panel?.contentView as? HUDContainerView else { return false }
        isExiting = true
        container.transition(visible: false, reduceMotion: reduceMotion(),
                             duration: configuration.hudExitDuration, configuration: configuration)
        return true
    }

    private func completeDismiss(generation: UInt64) {
        guard generation == self.generation, isExiting else { return }
        panel?.orderOut(nil)
        isExiting = false
        removeMouseMonitors()
    }
}
