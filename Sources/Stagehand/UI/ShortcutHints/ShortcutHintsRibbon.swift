import AppKit
import SwiftUI
import StagehandPlatform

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
