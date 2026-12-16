import AppKit
import Testing
@testable import Stagehand
import StagehandCore
@testable import StagehandPlatform
import StagehandTestSupport

@MainActor
@Test func focusBorderStaysBetweenNormalAndFloatingWindows() throws {
    let overlays = NavigationOverlays()
    defer { overlays.hide() }

    overlays.updateBorder(frame: CGRect(x: 0, y: 0, width: 100, height: 100), visible: true)

    #expect(!overlays.borderPanels.isEmpty)
    for border in overlays.borderPanels {
        #expect(border.level.rawValue > NSWindow.Level.normal.rawValue)
        #expect(border.level.rawValue < NSWindow.Level.floating.rawValue)
    }
}

@MainActor
@Test func focusBorderOutlinesAttachedSheetAndKeepsProtectedSheetClear() throws {
    let overlays = NavigationOverlays()
    defer { overlays.hide() }
    let primaryTop = try #require(NSScreen.screens.first).frame.maxY
    let window = CGRect(x: 100, y: 100, width: 800, height: 600)
    let sheetFrame = CGRect(x: 370, y: 128, width: 260, height: 254)
    let sheet = FocusOutlineGeometry.Sheet(frame: sheetFrame, cornerRadius: 26)

    overlays.updateBorder(frame: window, sheet: sheet, visible: true, cornerRadius: 16,
                          focusChanged: true, raiseBorder: false)

    func screenFrame(_ panel: OverlayPanel) -> CGRect {
        CGRect(x: panel.frame.minX, y: primaryTop - panel.frame.maxY,
               width: panel.frame.width, height: panel.frame.height)
    }
    let visiblePanels = overlays.borderPanels.filter(\.isVisible)
    let shown = visiblePanels.map(screenFrame)
    let sheetPanels = shown.filter { sheetFrame.contains($0) }
    let windowPanels = shown.filter { !sheetFrame.contains($0) }
    #expect(sheetPanels.count == 4)
    #expect(sheetPanels.allSatisfy { !$0.intersects(sheetFrame.insetBy(dx: FocusOutlineGeometry.edgeLightDepth, dy: 26)) })
    #expect(!windowPanels.isEmpty)
    #expect(windowPanels.allSatisfy { !$0.intersects(sheetFrame) })
    #expect(visiblePanels.allSatisfy { panel in
        panel.contentView?.layer?.sublayers?.first?.sublayers?.allSatisfy { !$0.isHidden } == true
    })

    overlays.updateBorder(
        frame: window,
        sheet: FocusOutlineGeometry.Sheet(frame: sheetFrame, cornerRadius: 26, avoidsOverlay: true),
        visible: true, cornerRadius: 16, focusChanged: false, raiseBorder: false
    )
    let protectedShown = overlays.borderPanels.filter(\.isVisible).map(screenFrame)
    #expect(!protectedShown.isEmpty)
    #expect(protectedShown.allSatisfy { !$0.intersects(sheetFrame) })
}

@MainActor
@Test(arguments: [
    (CGFloat(0), CGRect(x: 0, y: 0, width: 260, height: 254), true, 27, CGFloat(26)),
    (CGFloat(16), CGRect(x: 0, y: 0, width: 400, height: 300), true, 27, CGFloat(16)),
    (CGFloat(0), CGRect(x: 0, y: 0, width: 800, height: 600), false, 27, CGFloat(0)),
    (nil, CGRect(x: 0, y: 0, width: 800, height: 600), false, 27, CGFloat(16)),
    (CGFloat(0), CGRect(x: 0, y: 0, width: 260, height: 254), true, 15, CGFloat(9)),
    (CGFloat(0), CGRect(x: 0, y: 0, width: 40, height: 30), true, 27, CGFloat(15)),
] as [(CGFloat?, CGRect, Bool, Int, CGFloat)])
func resolvedCornerRadiusUsesGlassAlertRadiusForZeroRadiusSheetsAndDialogs(
    native: CGFloat?, window: CGRect, isSheetOrDialog: Bool, majorOSVersion: Int, expected: CGFloat
) {
    #expect(WindowCornerRadius.displayedRadius(
        native, window: window, isSheetOrDialog: isSheetOrDialog, majorOSVersion: majorOSVersion
    ) == expected)
}

@MainActor
@Test func edgeLightIsBrightestAtTheEdgeAndGoneBeyondItsDepth() throws {
    let tile = try #require(EdgeLightMask.tile(cornerRadius: 16))
    let data = try #require(tile.image.dataProvider?.data)
    let bytes = try #require(CFDataGetBytePtr(data))
    let row = tile.image.height / 2
    func alpha(pointsFromLeftEdge points: CGFloat) -> Int {
        let column = Int(points * EdgeLightMask.scale)
        return Int(bytes[row * tile.image.bytesPerRow + column * 4 + 3])
    }
    let depth = FocusOutlineGeometry.edgeLightDepth

    #expect(alpha(pointsFromLeftEdge: 0) > 128)
    #expect(alpha(pointsFromLeftEdge: 0) > alpha(pointsFromLeftEdge: 4))
    #expect(alpha(pointsFromLeftEdge: 4) > alpha(pointsFromLeftEdge: 10))
    #expect(alpha(pointsFromLeftEdge: 10) > alpha(pointsFromLeftEdge: depth))
    #expect(alpha(pointsFromLeftEdge: depth) <= 4)
    #expect(alpha(pointsFromLeftEdge: CGFloat(tile.image.width) / EdgeLightMask.scale / 2) == 0)
}

@MainActor
@Test func suspendKeepsThePanelsAndHideReleasesThem() throws {
    let overlays = NavigationOverlays()
    defer { overlays.hide() }
    let frame = CGRect(x: 0, y: 0, width: 100, height: 100)
    overlays.updateBorder(frame: frame, visible: true)
    let panels = overlays.borderPanels
    #expect(!panels.isEmpty)

    overlays.suspend()
    #expect(panels.allSatisfy { !$0.isVisible })
    overlays.updateBorder(frame: frame, visible: true)
    let reused = overlays.borderPanels.elementsEqual(panels, by: ===)
    #expect(reused)
    #expect(panels.allSatisfy { $0.isVisible })

    overlays.hide()
    #expect(overlays.borderPanels.isEmpty)
}

@Test func shortcutRibbonFollowsTheCurrentBindings() throws {
    let sections = ShortcutHintSection.sections(for: ShortcutBinding.defaults)
    #expect(sections.map(\.title) == ["Navigate", "Move window", "Tile", "Size", "Stagehand"])
    let hints = sections.flatMap(\.hints)
    #expect(hints.contains(ShortcutHint(title: "Window", modifiers: "⌃ ⌥", keys: ["←", "→"])))
    #expect(hints.contains(ShortcutHint(title: "Go to space", modifiers: "⌃ ⌥", keys: ["1–9"])))
    #expect(hints.contains(ShortcutHint(title: "Share with", modifiers: "⌃ ⌥ ⇧", keys: ["1–9"])))
    #expect(hints.contains(ShortcutHint(title: "Width", modifiers: "⌃ ⌥", keys: ["-", "="])))
    #expect(hints.contains(ShortcutHint(title: "Shortcuts", modifiers: "⌃ ⌥ ⌘", keys: ["/"])))

    var bindings = ShortcutBinding.defaults
    for index in bindings.indices where bindings[index].id == "focusPrevious" || bindings[index].id == "togglePause" {
        bindings[index].isEnabled = false
    }
    let edited = ShortcutHintSection.sections(for: bindings).flatMap(\.hints)
    #expect(edited.contains(ShortcutHint(title: "Window", modifiers: "⌃ ⌥", keys: ["→"])))
    #expect(!edited.contains { $0.title == "Pause" })
}

@MainActor
@Test func shortcutRibbonToggleCommandDoesNotMoveFocus() throws {
    let binding = try #require(ShortcutBinding.defaults.first { $0.id == "toggleShortcutHints" })
    #expect(binding.action == .toggleShortcutHints)
    #expect(binding.action.isStagehandCommand)
    #expect(ShortcutBinding.validationIssue(key: binding.key, modifiers: binding.modifiers,
                                            keyLabel: binding.keyLabel) == nil)
}

@MainActor
@Test func shortcutRibbonPanelFitsItsContent() throws {
    let ribbon = ShortcutHintsRibbon(reduceMotion: { true })
    defer { ribbon.hide() }
    ribbon.setContent(ShortcutBinding.defaults, swipeTip: nil)
    ribbon.toggle()

    let panel = try #require(ribbon.panel)
    let padding = HUDContainerView.padding * 2
    #expect(abs(panel.frame.width - padding - ShortcutHintsView.width) <= 1)
    #expect(panel.frame.height - padding > 300)
    let visible = try #require(ribbon.screen()).visibleFrame
    #expect(abs(panel.frame.maxX - HUDContainerView.padding - (visible.maxX - ShortcutHintsRibbon.edgeInset)) <= 1)
    #expect(abs(panel.frame.minY + HUDContainerView.padding - (visible.minY + ShortcutHintsRibbon.edgeInset)) <= 1)
    #expect(panel.ignoresMouseEvents)
    #expect(!panel.canBecomeKey)
}

@MainActor
@Test func shortcutRibbonTogglesAndExpires() async throws {
    #expect(ShortcutHintsRibbon.visibleDuration == .seconds(4))
    let ribbon = ShortcutHintsRibbon(reduceMotion: { true })
    defer { ribbon.hide() }
    ribbon.setContent(ShortcutBinding.defaults, swipeTip: nil)
    ribbon.toggle()
    #expect(ribbon.isShowing)
    ribbon.toggle()
    await waitUntil { ribbon.panel?.isVisible != true }
    #expect(!ribbon.isShowing)
    #expect(ribbon.panel?.isVisible == false)
}

@MainActor
@Test func shortcutRibbonSwipeTipFollowsTheSwipeSettings() {
    #expect(ShortcutHintsModel.swipeTip(enabled: false, reversed: true) == nil)
    let plain = ShortcutHintsModel.swipeTip(enabled: true, reversed: false)
    #expect(plain?.contains("three fingers") == true)
    #expect(plain?.contains("Swipe left") == false)
    #expect(ShortcutHintsModel.swipeTip(enabled: true, reversed: true)?.contains("Swipe left for →") == true)
}

@MainActor
@Test func shortcutRibbonStaysWhileThePointerIsOverIt() async throws {
    var pointer = CGPoint(x: -10_000, y: -10_000)
    let ribbon = ShortcutHintsRibbon(reduceMotion: { true }, pointerLocation: { pointer })
    defer { ribbon.hide() }
    ribbon.setContent(ShortcutBinding.defaults, swipeTip: nil)
    ribbon.show(for: .milliseconds(50))
    let panel = try #require(ribbon.panel)
    pointer = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
    ribbon.pointerMoved()
    #expect(ribbon.pointerInside)

    try await Task.sleep(for: .milliseconds(500))
    #expect(ribbon.isShowing)

    pointer = CGPoint(x: -10_000, y: -10_000)
    ribbon.pointerMoved()
    await waitUntil { !panel.isVisible }
    #expect(!panel.isVisible)
}

@MainActor
@Test func appIconsAreLookedUpOnce() {
    let first = AppIconCache.icon(for: "com.apple.finder")
    #expect(first != nil)
    #expect(AppIconCache.icon(for: "com.apple.finder") === first)
    #expect(AppIconCache.icon(for: "invalid.stagehand.none") == nil)
}

@Test func appBarPanelKeepsItsFrameAcrossWindowCounts() {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let visible = CGRect(x: 0, y: 0, width: 1512, height: 944)
    for notch in [false, true] {
        func layout(_ count: Int) -> NavigationHUDGeometry {
            NavigationHUDGeometry.layout(
                screenFrame: screen, visibleFrame: visible, safeAreaTop: notch ? 38 : 0,
                auxiliaryLeft: notch ? CGRect(x: 0, y: 944, width: 662, height: 38) : nil,
                auxiliaryRight: notch ? CGRect(x: 850, y: 944, width: 662, height: 38) : nil,
                windowCount: count)
        }
        let narrow = layout(2)
        let wide = layout(30)
        #expect(narrow.panelFrame == wide.panelFrame)
        #expect(narrow.contentFrame.width < wide.contentFrame.width)
        #expect(wide.panelFrame.contains(narrow.contentFrame))
        #expect(narrow.contentFrame.midX == wide.contentFrame.midX)
    }
    let small = CGRect(x: 0, y: 0, width: 400, height: 600)
    func clamped(_ count: Int) -> NavigationHUDGeometry {
        NavigationHUDGeometry.layout(screenFrame: small, visibleFrame: small, safeAreaTop: 0,
                                     auxiliaryLeft: nil, auxiliaryRight: nil, windowCount: count)
    }
    #expect(clamped(2).panelFrame == clamped(30).panelFrame)
    #expect(clamped(2).panelFrame.contains(clamped(2).contentFrame))
    #expect(clamped(30).contentFrame.width == small.width - 32)
}

@MainActor
@Test func appBarTakesThePointerOnlyOverTheBar() throws {
    var pointer = CGPoint(x: -10_000, y: -10_000)
    var pressed = true
    let overlays = NavigationOverlays(reduceMotion: { true }, pointerLocation: { pointer }, pointerPressed: { pressed })
    defer { overlays.hide() }
    let window = WindowRecord(id: "a", appName: "App", title: "a", bundleIdentifier: "test.app", pid: 1,
                              frame: CGRect(x: 0, y: 0, width: 100, height: 100), isResizable: true)
    overlays.showNavigation(state: WorkspaceState(spaces: [SpaceState(windowIDs: ["a"], focusedWindowID: "a")]),
                            windows: [window])
    let hud = try #require(overlays.hud)
    #expect(hud.ignoresMouseEvents)

    let bar = hud.frame.insetBy(dx: 0, dy: NavigationHUDGeometry.padding)
    pointer = CGPoint(x: hud.frame.midX, y: bar.midY)
    overlays.pointerMoved()
    #expect(hud.ignoresMouseEvents)
    pressed = false
    overlays.pointerMoved()
    #expect(!hud.ignoresMouseEvents)

    pointer = CGPoint(x: hud.frame.minX + 4, y: bar.midY)
    overlays.pointerMoved()
    #expect(hud.ignoresMouseEvents)

    pointer = CGPoint(x: hud.frame.midX, y: bar.midY)
    overlays.showWarning("Stagehand paused")
    #expect(hud.ignoresMouseEvents)
}
