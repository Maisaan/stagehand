import AppKit
import SwiftUI
import StagehandPlatform

@MainActor
final class ShortcutHintsRibbon {
    static let edgeInset: CGFloat = 12
    static let visibleDuration: Duration = .seconds(4)
    static let pointerExitDelay: Duration = .milliseconds(450)
    private(set) var panel: OverlayPanel?
    private var hostingView: NSHostingView<ShortcutHintsView>?
    private let model = ShortcutHintsModel()
    private let configuration = InterfaceAnimationConfiguration.default
    private let reduceMotion: () -> Bool
    private var contentSize: CGSize?
    private var generation: UInt64 = 0
    private var isExiting = false
    private var dismissTask: Task<Void, Never>?
    private let pointerLocation: () -> CGPoint
    private var mouseMonitors: [Any] = []
    private(set) var pointerInside = false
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

    var isShowing: Bool { panel?.isVisible == true && !isExiting }

    func show(for duration: Duration = visibleDuration) {
        present()
        scheduleDismiss(after: duration)
    }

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
        panel = nil
        hostingView = nil
    }

    private func makePanel() -> OverlayPanel {
        let panel = OverlayPanel(level: .statusBar)
        let hosting = NSHostingView(rootView: ShortcutHintsView(model: model))
        hosting.sizingOptions = [.intrinsicContentSize]
        panel.contentView = HUDContainerView(hostingView: hosting, anchoredToBottom: true)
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
