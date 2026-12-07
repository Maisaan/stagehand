import CoreGraphics
import Testing
@testable import StagehandCore

@Test func outlinePanelsHoldTheStrokeAndCornersButNotTheInterior() {
    let window = CGRect(x: 100, y: 50, width: 800, height: 600)
    let panels = FocusOutlineGeometry.panelFrames(window: window, cornerRadius: 16, depth: 2)

    #expect(panels == [
        CGRect(x: 100, y: 50, width: 800, height: 16),
        CGRect(x: 100, y: 634, width: 800, height: 16),
        CGRect(x: 100, y: 66, width: 2, height: 568),
        CGRect(x: 898, y: 66, width: 2, height: 568),
    ])
    #expect(panels.allSatisfy { !$0.intersects(window.insetBy(dx: 16, dy: 16)) })
}

/// The edge light reaches further in than a tight corner, so every strip is as deep as
/// the light and none reaches past it.
@Test func outlinePanelsAreAsDeepAsTheEdgeLight() {
    let window = CGRect(x: 100, y: 50, width: 800, height: 600)
    let depth = FocusOutlineGeometry.edgeLightDepth
    let panels = FocusOutlineGeometry.segments(window: window, cornerRadius: 10, sheet: nil).map(\.panel)

    #expect(panels == [
        CGRect(x: 100, y: 50, width: 800, height: depth),
        CGRect(x: 100, y: 650 - depth, width: 800, height: depth),
        CGRect(x: 100, y: 50 + depth, width: depth, height: 600 - 2 * depth),
        CGRect(x: 900 - depth, y: 50 + depth, width: depth, height: 600 - 2 * depth),
    ])
    #expect(panels.allSatisfy { !$0.intersects(window.insetBy(dx: depth, dy: depth)) })
}

/// Xcode's sign-in sheet hangs below its short Settings window: the bottom edge stops
/// either side of it, and no panel touches the sheet.
@Test func outlinePanelsStopAtASheetThatCrossesTheWindowsEdge() {
    let window = CGRect(x: 0, y: 0, width: 1_000, height: 400)
    let sheet = CGRect(x: 200, y: 40, width: 600, height: 960)
    let panels = FocusOutlineGeometry.panelFrames(window: window, cornerRadius: 16, depth: 2, cutout: sheet)

    #expect(panels.allSatisfy { !$0.intersects(sheet) })
    #expect(panels.contains(CGRect(x: 0, y: 384, width: 200, height: 16)))
    #expect(panels.contains(CGRect(x: 800, y: 384, width: 200, height: 16)))
    #expect(panels.contains(CGRect(x: 0, y: 0, width: 1_000, height: 16)))
}

@Test func outlinePanelsFitATinyWindow() {
    let window = CGRect(x: 0, y: 0, width: 20, height: 10)
    let panels = FocusOutlineGeometry.panelFrames(window: window, cornerRadius: 16, depth: 2)

    #expect(panels == [CGRect(x: 0, y: 0, width: 20, height: 5), CGRect(x: 0, y: 5, width: 20, height: 5)])
    #expect(FocusOutlineGeometry.panelFrames(window: .zero, cornerRadius: 16, depth: 2).isEmpty)
}

@Test func attachedSheetGetsItsOwnEdgeLightOutlineAndCutsOutTheWindow() {
    let window = CGRect(x: 0, y: 0, width: 1_000, height: 800)
    let sheet = FocusOutlineGeometry.Sheet(frame: CGRect(x: 370, y: 28, width: 260, height: 254), cornerRadius: 26)
    let segments = FocusOutlineGeometry.segments(window: window, cornerRadius: 16, sheet: sheet)
    let windowSegments = segments.filter { !$0.isSheet }
    let sheetSegments = segments.filter(\.isSheet)

    #expect(sheetSegments.map(\.panel) == FocusOutlineGeometry.panelFrames(
        window: sheet.frame, cornerRadius: 26, depth: FocusOutlineGeometry.edgeLightDepth))
    #expect(sheetSegments.allSatisfy { $0.outline == sheet.frame && $0.cornerRadius == 26 })
    #expect(sheetSegments.allSatisfy {
        !$0.panel.intersects(sheet.frame.insetBy(dx: FocusOutlineGeometry.edgeLightDepth, dy: 26))
    })
    #expect(!windowSegments.isEmpty)
    #expect(windowSegments.allSatisfy { !$0.panel.intersects(sheet.frame) })
}

@Test func protectedSheetReceivesNoOverlayPanels() {
    let window = CGRect(x: 0, y: 0, width: 1_000, height: 800)
    let sheet = FocusOutlineGeometry.Sheet(
        frame: CGRect(x: 300, y: 28, width: 400, height: 300),
        cornerRadius: 16,
        avoidsOverlay: true
    )
    let segments = FocusOutlineGeometry.segments(window: window, cornerRadius: 16, sheet: sheet)

    #expect(!segments.isEmpty)
    #expect(segments.allSatisfy { !$0.isSheet && !$0.panel.intersects(sheet.frame) })
}

@Test func withoutASheetOnlyTheWindowIsOutlined() {
    let window = CGRect(x: 0, y: 0, width: 800, height: 600)
    let segments = FocusOutlineGeometry.segments(window: window, cornerRadius: 16, sheet: nil)
    #expect(segments.map(\.panel) == FocusOutlineGeometry.panelFrames(
        window: window, cornerRadius: 16, depth: FocusOutlineGeometry.edgeLightDepth))
    #expect(segments.allSatisfy { !$0.isSheet && $0.outline == window })
}
