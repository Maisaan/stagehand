import AppKit
import SwiftUI
import QuartzCore
import StagehandCore
import StagehandPlatform

@MainActor
final class NavigationOverlays {
    private static let navigationHUDDwell: Duration = .milliseconds(750)

    private(set) var borderPanels: [OverlayPanel] = []
    private(set) var hud: OverlayPanel?
    private var hudGeneration: UInt64 = 0
    private var hudIsExiting = false
    private var dismissTask: Task<Void, Never>?
    let hudModel = NavigationHUDModel()
    private let shortcutHints: ShortcutHintsRibbon
    private let desktopCards: DesktopCards
    private var fileExplorer: FileExplorerPanel?
    var fileExplorerHotCornerEnabled = false
    var onFocusWindow: ((String, Int?) -> Void)?
    var onSelectSpace: ((Int) -> Void)?
    var onShareWindow: ((String, Int) -> Void)?
    var onRemoveWindow: ((String, Int?) -> Void)?
    var navigationDisplays: (() -> [NavigationDisplay])?
    var spaceBorderColor: ((Int) -> NSColor)?
    var canRevealNavigation: (() -> Bool)?
    var pointerCarriesDrop: (() -> Bool)?
    var onPointerMoved: (() -> Void)? {
        didSet { if onPointerMoved != nil { installMouseMonitors() } }
    }
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    /// The pointer over one of these reveals the bar on that display.
    private var hoverFrames: [(frame: CGRect, corner: FileExplorerCorner, display: NavigationDisplay)] = []
    private var contentFrame: CGRect?
    /// The display the bar was last presented on, and the workspace it last published.
    private var presentedDisplay: NavigationDisplay?
    private var navigationState: (state: WorkspaceState, windows: [WindowRecord])?
    private var pointerKeepsHUDVisible = false
    private let reduceMotion: () -> Bool
    private let pointerLocation: () -> CGPoint
    private let pointerPressed: () -> Bool
    private var borderColor = BorderView.defaultColor

    init(reduceMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion },
         pointerLocation: @escaping () -> CGPoint = { NSEvent.mouseLocation },
         pointerPressed: @escaping () -> Bool = { NSEvent.pressedMouseButtons != 0 }) {
        self.reduceMotion = reduceMotion
        self.pointerLocation = pointerLocation
        self.pointerPressed = pointerPressed
        shortcutHints = ShortcutHintsRibbon(reduceMotion: reduceMotion)
        desktopCards = DesktopCards(reduceMotion: reduceMotion)
        desktopCards.spaceColor = { [weak self] index in self?.spaceBorderColor?(index) ?? BorderView.defaultColor }
        shortcutHints.screen = { [weak self] in self?.screen(of: self?.focusedNavigationDisplay) }
        hudModel.onFocusWindow = { [weak self] id in self?.onFocusWindow?(id, self?.presentedOtherSpaceIndex) }
        hudModel.onSelectSpace = { [weak self] index in self?.onSelectSpace?(index) }
        hudModel.onShareWindow = { [weak self] id, index in self?.onShareWindow?(id, index) }
        hudModel.onRemoveWindow = { [weak self] id in self?.onRemoveWindow?(id, self?.presentedOtherSpaceIndex) }
        hudModel.onContentChange = { [weak self] in
            self?.presentHUD(dismissAfter: Self.navigationHUDDwell)
        }
    }

    private func borderPanel(at index: Int) -> OverlayPanel {
        if borderPanels.indices.contains(index) { return borderPanels[index] }
        // Stay above clicked normal windows and below floating windows such as picture-in-picture.
        let panel = OverlayPanel(level: NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue + 1))
        let borderView = BorderView()
        borderView.color = borderColor
        panel.contentView = borderView
        panel.hasShadow = false
        borderPanels.append(panel)
        return panel
    }

    func setBorderColor(_ color: NSColor) {
        guard !borderColor.isEqual(color) || !hudModel.appBarColor.isEqual(color) else { return }
        borderColor = color
        for panel in borderPanels { (panel.contentView as? BorderView)?.color = color }
        hudModel.appBarColor = color
    }

    private func hudPanel() -> OverlayPanel {
        if let hud { return hud }
        let panel = OverlayPanel(level: .statusBar)
        panel.contentView = HUDContainerView(model: hudModel)
        panel.hasShadow = false
        // While the panel takes the pointer, its moves reach the local monitor only if the
        // panel accepts them; see the container's tracking area.
        panel.acceptsMouseMovedEvents = true
        hud = panel
        return panel
    }

    func updateBorder(
        frame: CGRect,
        sheet: FocusOutlineGeometry.Sheet? = nil,
        visible: Bool,
        cornerRadius: CGFloat,
        focusChanged: Bool = false,
        raiseBorder: Bool = false
    ) {
        guard visible, let primary = NSScreen.screens.first else {
            orderOutBorder()
            return
        }
        let pieces = FocusOutlineGeometry.segments(window: frame, cornerRadius: cornerRadius, sheet: sheet)
        let windowOpacity: CGFloat = (sheet != nil && sheet?.avoidsOverlay == false)
            ? BorderView.sheetOwnerOpacity : 1
        func appKitFrame(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX, y: primary.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
        }
        let panels = pieces.indices.map(borderPanel(at:))
        // Frame changes remain synchronous, including throughout a native live resize.
        // Each is a WindowServer round trip, which queues behind a slow window-list call.
        MainThreadActivity.during("borderWindow setFrame") {
            for (panel, piece) in zip(panels, pieces) {
                let converted = appKitFrame(piece.panel)
                if panel.frame != converted { panel.setFrame(converted, display: false) }
                (panel.contentView as? BorderView)?.showOutline(
                    of: piece.outline, radius: piece.cornerRadius, from: piece.panel,
                    opacity: piece.isSheet ? 1 : windowOpacity)
            }
        }
        let unused = borderPanels.dropFirst(pieces.count).filter(\.isVisible)
        if !unused.isEmpty {
            MainThreadActivity.during("borderWindow orderOut") { unused.forEach { $0.orderOut(nil) } }
        }
        let raised = panels.filter { !$0.isVisible || focusChanged || raiseBorder }
        if !raised.isEmpty {
            // Relative ordering does not reliably raise a panel above another app's
            // window. Front ordering is confined to the border's window level.
            MainThreadActivity.during("borderWindow orderFront") { raised.forEach { $0.orderFrontRegardless() } }
        }
        if focusChanged {
            for layer in panels.compactMap({ $0.contentView?.layer }) { addFocusReveal(to: layer) }
        }
    }

    private func orderOutBorder() {
        let visible = borderPanels.filter(\.isVisible)
        guard !visible.isEmpty else { return }
        MainThreadActivity.during("borderWindow orderOut") { visible.forEach { $0.orderOut(nil) } }
    }

    private func addFocusReveal(to layer: CALayer) {
        let configuration = hudModel.interfaceAnimationConfiguration
        let reveal = CABasicAnimation(keyPath: "opacity")
        reveal.fromValue = layer.animation(forKey: "focusReveal") == nil
            ? configuration.focusRevealOpacity
            : (layer.presentation()?.opacity ?? Float(configuration.focusRevealOpacity))
        reveal.toValue = 1
        reveal.duration = configuration.focusRevealDuration
        reveal.timingFunction = RibbonAnimationCurve.easeOut.mediaTimingFunction
        layer.add(reveal, forKey: "focusReveal")
    }

    func showNavigation(state: WorkspaceState, windows: [WindowRecord]) {
        fileExplorer?.dismiss(animated: false)
        presentedDisplay = focusedNavigationDisplay
        MainThreadActivity.during("navigation overlay show") {
            updateNavigation(state: state, windows: windows)
            if hudModel.showingSpaces { hudModel.showingSpaces = false }
            if hudModel.warning != nil { hudModel.warning = nil }
            presentHUD(dismissAfter: Self.navigationHUDDwell)
        }
        let wanted = desktopCardContents(state: state)
        desktopCards.fadeOut(keeping: Dictionary(wanted.map { ($0.display.number, $0.content) },
                                                 uniquingKeysWith: { first, _ in first }))
    }

    func settleDesktopCards(state: WorkspaceState) {
        MainThreadActivity.during("desktopCard settle") {
            desktopCards.settle(desktopCardContents(state: state))
        }
    }

    func refreshDesktopCardColors() {
        desktopCards.refreshSpaceColors()
    }

    private func desktopCardContents(state: WorkspaceState)
        -> [(display: NavigationDisplay, content: DesktopCardContent)] {
        return (navigationDisplays?() ?? []).compactMap { display in
            guard state.spaces.indices.contains(display.spaceIndex),
                  let content = DesktopCardContent(space: state.spaces[display.spaceIndex],
                                                   spaceIndex: display.spaceIndex)
            else { return nil }
            return (display, content)
        }
    }

    func setShortcutHints(_ bindings: [ShortcutBinding], swipeTip: String?) {
        shortcutHints.setContent(bindings, swipeTip: swipeTip)
    }

    func toggleFileExplorer(requiresNotchHover: Bool) {
        if fileExplorer?.isOpen == true {
            fileExplorer?.dismiss()
            return
        }
        guard let screen = fileExplorerScreen(requiresNotchHover: requiresNotchHover) else { return }
        showFiles(on: screen)
    }

    func fileExplorerScreen(requiresNotchHover: Bool) -> NSScreen? {
        guard !pointerPressed() else { return nil }
        let point = pointerLocation()
        if let hovered = hoverFrames.first(where: { $0.frame.contains(point) }) {
            return NSScreen.screen(displayNumber: hovered.display.number)
        }
        return requiresNotchHover ? nil : screen(of: focusedNavigationDisplay)
    }

    private func showFiles(on screen: NSScreen) {
        // The app bar and the explorer share the notch. Retire the bar before
        // expanding, including any pending exit from the earlier hover.
        dismissTask?.cancel()
        hudIsExiting = false
        pointerKeepsHUDVisible = false
        contentFrame = nil
        hud?.orderOut(nil)
        let panel = fileExplorer ?? FileExplorerPanel()
        fileExplorer = panel
        panel.present(on: screen, reduceMotion: reduceMotion())
    }

    private func updateFileCorner(at point: CGPoint, modifiers: NSEvent.ModifierFlags) {
        guard fileExplorerHotCornerEnabled,
              let target = hoverFrames.first(where: { $0.corner.matches(point, modifiers: modifiers) }),
              !pointerPressed(), fileExplorer?.isVisible != true, canRevealNavigation?() == true,
              let screen = NSScreen.screen(displayNumber: target.display.number) else { return }
        showFiles(on: screen)
    }

    func toggleShortcutHints() {
        shortcutHints.toggle()
    }

    /// Keep hover content current without opening the bar during background reconciliation.
    func updateNavigation(state: WorkspaceState, windows: [WindowRecord]) {
        navigationState = (state, windows)
        if let presented = presentedDisplay {
            presentedDisplay = navigationDisplays?().first { $0.number == presented.number } ?? focusedNavigationDisplay
        }
        // Publishing to the app bar's model re-renders its SwiftUI content synchronously.
        MainThreadActivity.during("hudModel update") { publishNavigation() }
        if canRevealNavigation != nil {
            installMouseMonitors()
            if hoverFrames.map(\.display.number) != navigationDisplays?().map(\.number) { updateHoverFrames() }
        }
    }

    /// The bar shows the space of the display it is on: the focused space, or the space
    /// another display shows while the pointer is over that display's bar.
    private func publishNavigation() {
        guard let navigationState else { return }
        let state = navigationState.state
        let content = NavigationHUDContent(state: state, otherSpaceIndex: presentedOtherSpaceIndex,
                                           display: presentedDisplay?.id)
        let recordsByID = Dictionary(navigationState.windows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let records = content.space.windowIDs.compactMap { recordsByID[$0] }
        let tiles = NavigationHUDModel.tiles(of: content.space, records: recordsByID)
        let space = content.spaceIndex + 1
        if hudModel.space != space { hudModel.space = space }
        if hudModel.windows != records { hudModel.windows = records }
        if hudModel.tiles != tiles { hudModel.tiles = tiles }
        hudModel.setFocusedID(content.space.focusedWindowID, animate: hud?.isVisible == true)
        if hudModel.spaces != state.spaces { hudModel.spaces = state.spaces }
        if hudModel.availableSpaceIndices != content.availableSpaceIndices {
            hudModel.availableSpaceIndices = content.availableSpaceIndices
        }
    }

    private var focusedNavigationDisplay: NavigationDisplay? {
        navigationDisplays?().first(where: \.isFocused)
    }

    /// Set while the bar shows a display other than the focused one.
    private var presentedOtherSpaceIndex: Int? {
        presentedDisplay.flatMap { $0.isFocused ? nil : $0.spaceIndex }
    }

    private func screen(of display: NavigationDisplay?) -> NSScreen? {
        display.flatMap { NSScreen.screen(displayNumber: $0.number) } ?? NSScreen.screens.first
    }

    private func installMouseMonitors() {
        guard globalMouseMonitor == nil, localMouseMonitor == nil else { return }
        // No move follows a release until the pointer moves, so a press released over the
        // bar's padding would leave the padding catching the next click.
        let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseUp, .rightMouseUp,
                                             .otherMouseUp, .flagsChanged]
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: events) { [weak self] event in
            MainActor.assumeIsolated { self?.pointerMoved(event.type, modifiers: event.modifierFlags) }
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
            self?.pointerMoved(event.type, modifiers: event.modifierFlags)
            return event
        }
        updateHoverFrames()
    }

    private func updateHoverFrames() {
        hoverFrames = (navigationDisplays?() ?? []).compactMap { display in
            NSScreen.screen(displayNumber: display.number).map { screen in
                let corner = FileExplorerCorner(screenFrame: screen.frame)
                return (hoverFrame(on: screen), corner, display)
            }
        }
    }

    private func hoverFrame(on screen: NSScreen) -> CGRect {
        let geometry = NavigationHUDGeometry.layout(
            screenFrame: screen.frame, visibleFrame: screen.visibleFrame,
            safeAreaTop: screen.safeAreaInsets.top,
            auxiliaryLeft: screen.auxiliaryTopLeftArea, auxiliaryRight: screen.auxiliaryTopRightArea,
            windowCount: hudModel.displayedItemCount)
        let width = max(120, (screen.auxiliaryTopRightArea?.minX ?? 0) - (screen.auxiliaryTopLeftArea?.maxX ?? 0))
        return CGRect(x: geometry.contentFrame.midX - width / 2,
                      y: geometry.contentFrame.maxY - 4, width: width,
                      height: screen.frame.maxY - geometry.contentFrame.maxY + 5)
    }

    /// A panel that accepts mouse events catches every click in its frame, including the
    /// transparent padding that holds the bar's shadow: on 2026-10-27 a click a few points
    /// beside the bar never reached the app under it. Only the bar itself takes the pointer,
    /// and not while it shows a warning or another app's drag-and-drop passes over it.
    private func hudIgnoresPointer(at point: CGPoint) -> Bool {
        contentFrame?.contains(point) != true || hudModel.warning != nil || pointerCarriesDrop?() == true
    }

    func pointerMoved(_ event: NSEvent.EventType = .mouseMoved, modifiers: NSEvent.ModifierFlags = []) {
        // Pressing the keys while already in the corner also opens the explorer.
        if event == .flagsChanged {
            if fileExplorerHotCornerEnabled { updateFileCorner(at: pointerLocation(), modifiers: modifiers) }
            return
        }
        onPointerMoved?()
        let point = pointerLocation()
        // A mouse-up after dropping a file in the corner must not open the explorer.
        if event == .mouseMoved { updateFileCorner(at: point, modifiers: modifiers) }
        guard fileExplorer?.isVisible != true else { return }
        // A press keeps the panel as it was, so a press on the bar keeps its release,
        // and a drag that started elsewhere is not taken over.
        if let hud, hud.ignoresMouseEvents != hudIgnoresPointer(at: point), !pointerPressed() {
            hud.ignoresMouseEvents.toggle()
        }
        let hovered = hoverFrames.first { $0.frame.contains(point) }?.display
        let insideBar = hud?.isVisible == true && hudModel.warning == nil && contentFrame?.contains(point) == true
        let inside = hovered != nil || insideBar
        guard inside != pointerKeepsHUDVisible else { return }
        guard inside else {
            pointerKeepsHUDVisible = false
            if hud?.isVisible == true { scheduleDismiss(after: .milliseconds(450)) }
            return
        }
        guard !pointerPressed(), canRevealNavigation?() == true else { return }
        pointerKeepsHUDVisible = true
        hudModel.warning = nil
        if let hovered, hovered.number != presentedDisplay?.number {
            presentedDisplay = navigationDisplays?().first { $0.number == hovered.number } ?? hovered
            MainThreadActivity.during("hudModel update") { publishNavigation() }
        }
        presentHUD(dismissAfter: Self.navigationHUDDwell)
    }

    private func presentHUD(dismissAfter: Duration) {
        guard fileExplorer?.isVisible != true || hudModel.warning != nil else { return }
        guard let screen = screen(of: presentedDisplay ?? focusedNavigationDisplay) else { return }
        let hud = hudPanel()
        guard let container = hud.contentView as? HUDContainerView else { return }
        let reduced = reduceMotion()
        if hudModel.reduceMotion != reduced { hudModel.reduceMotion = reduced }
        let warningHeight = hudModel.warning.map { message in
            let textWidth = max(1, min(580, screen.visibleFrame.width - 32) - 69)
            return ceil((message as NSString).boundingRect(
                with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: NSFont.systemFont(ofSize: 12)]).height) + 36
        }
        let geometry = NavigationHUDGeometry.layout(
            screenFrame: screen.frame, visibleFrame: screen.visibleFrame,
            safeAreaTop: screen.safeAreaInsets.top,
            auxiliaryLeft: screen.auxiliaryTopLeftArea, auxiliaryRight: screen.auxiliaryTopRightArea,
            windowCount: hudModel.displayedItemCount, warningHeight: warningHeight)
        contentFrame = geometry.contentFrame
        hud.ignoresMouseEvents = hudIgnoresPointer(at: pointerLocation())
        updateHoverFrames()
        let wasVisible = hud.isVisible
        let wasExiting = hudIsExiting
        let panelChanged = hud.frame != geometry.panelFrame
        let notchChanged = container.attachedToNotch != geometry.attachedToNotch
        if notchChanged {
            hudModel.attachedToNotch = geometry.attachedToNotch
            container.attachedToNotch = geometry.attachedToNotch
        }
        if panelChanged {
            MainThreadActivity.during("hudWindow setFrame") { hud.setFrame(geometry.panelFrame, display: false) }
        }
        if panelChanged || notchChanged || container.contentRect != geometry.contentInPanel {
            container.contentRect = geometry.contentInPanel
            container.needsLayout = true
        }
        // The enter transform reads the bar's final bounds. A visible bar whose
        // contents alone changed can use AppKit's next layout and display pass.
        if panelChanged || notchChanged || ((!wasVisible || wasExiting) && container.needsLayout) {
            MainThreadActivity.during("hudWindow layout") { container.layoutSubtreeIfNeeded() }
            MainThreadActivity.during("hudWindow display") { hud.displayIfNeeded() }
        }
        hudGeneration &+= 1
        hudIsExiting = false
        dismissTask?.cancel()
        if !wasVisible {
            container.setHidden(
                reduceMotion: hudModel.reduceMotion,
                configuration: hudModel.interfaceAnimationConfiguration
            )
            MainThreadActivity.during("hudWindow orderFront") { hud.orderFrontRegardless() }
        }
        if !wasVisible || wasExiting {
            let configuration = hudModel.interfaceAnimationConfiguration
            MainThreadActivity.during("hud transition") {
                container.transition(
                    visible: true,
                    reduceMotion: hudModel.reduceMotion,
                    duration: configuration.hudEnterDuration,
                    configuration: configuration
                )
            }
        }
        if !pointerKeepsHUDVisible { scheduleDismiss(after: dismissAfter) }
    }

    private func scheduleDismiss(after delay: Duration) {
        dismissTask?.cancel()
        let generation = hudGeneration
        dismissTask = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled, let self, self.beginHUDDismiss(generation: generation) else { return }
            do {
                try await Task.sleep(for: .seconds(
                    self.hudModel.interfaceAnimationConfiguration.hudExitDuration
                ))
            } catch { return }
            guard !Task.isCancelled else { return }
            self.completeHUDDismiss(generation: generation)
        }
    }

    private func beginHUDDismiss(generation: UInt64) -> Bool {
        guard generation == hudGeneration, !hudIsExiting, !pointerKeepsHUDVisible,
              let container = hud?.contentView as? HUDContainerView else { return false }
        hudIsExiting = true
        let configuration = hudModel.interfaceAnimationConfiguration
        container.transition(
            visible: false,
            reduceMotion: reduceMotion(),
            duration: configuration.hudExitDuration,
            configuration: configuration
        )
        return true
    }

    private func completeHUDDismiss(generation: UInt64) {
        guard generation == hudGeneration, hudIsExiting else { return }
        MainThreadActivity.during("hudWindow orderOut") { hud?.orderOut(nil) }
        hudIsExiting = false
        hudModel.showingSpaces = false
    }

    func hide() {
        suspend()
        MainThreadActivity.during("overlays close") {
            borderPanels.forEach { $0.close() }
            hud?.close()
        }
        // Recreate on the next presentation so an explicit Start on a different native
        // Desktop binds the panels there without making them visible on every Desktop.
        borderPanels = []
        hud = nil
        fileExplorer = nil
        desktopCards.release()
    }

    /// Hides the overlays but keeps their panels for a resume, which always returns to
    /// the Desktop they were created on. A new HUD panel lays out and draws its content
    /// synchronously on first presentation, a 60-260 ms main-thread stall after unlock.
    func suspend() {
        fileExplorer?.dismiss(animated: false)
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
        if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor) }
        globalMouseMonitor = nil
        localMouseMonitor = nil
        hoverFrames = []
        contentFrame = nil
        presentedDisplay = nil
        pointerKeepsHUDVisible = false
        hudModel.showingSpaces = false
        dismissTask?.cancel()
        dismissTask = nil
        hudGeneration &+= 1
        hudIsExiting = false
        shortcutHints.hide()
        desktopCards.orderOutAll()
        MainThreadActivity.during("overlays orderOut") {
            borderPanels.forEach { $0.orderOut(nil) }
            hud?.orderOut(nil)
        }
    }

    func showWarning(_ message: String) {
        presentOnFocusedDisplay()
        hudModel.warning = message
        hudModel.warningIsNotice = false
        presentHUD(dismissAfter: .seconds(5))
    }

    /// The warning's place in the bar, for a short note that needs no action. Like a
    /// warning, it ignores the pointer and the panel never becomes key.
    func showNotice(_ message: String) {
        presentOnFocusedDisplay()
        hudModel.warning = message
        hudModel.warningIsNotice = true
        presentHUD(dismissAfter: .milliseconds(2_500))
    }

    private func presentOnFocusedDisplay() {
        guard presentedDisplay?.isFocused == false else { return }
        presentedDisplay = focusedNavigationDisplay
        MainThreadActivity.during("hudModel update") { publishNavigation() }
    }
}
