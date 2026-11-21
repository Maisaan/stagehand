import Foundation
import Testing

@Test func closingTheLastWindowLeavesItsSpaceAndPreservesOtherSpaceNumbers() {
    var state = WorkspaceState(spaces: [SpaceState(windowIDs: ["a"]), SpaceState(),
                                       SpaceState(windowIDs: ["closing"]), SpaceState(windowIDs: ["b"])], activeSpaceIndex: 2)
    state.reconcile(windowIDs: ["a", "b"])
    #expect(state.activeSpaceIndex == 0)
    #expect(state.focusedWindowID == "a")
    #expect(state.displayedSpaceIndices == [0, 3])
    #expect(state.spaces[3].windowIDs == ["b"])
    #expect(state.apply(.nextSpace) == true)
    #expect(state.activeSpaceIndex == 3)
    #expect(state.apply(.previousSpace) == true)
    #expect(state.activeSpaceIndex == 0)
}

@Test func closingFirstOccupiedSpaceFallsForwardAndClosingAllWindowsKeepsOneEmptySpace() {
    var state = WorkspaceState(spaces: [SpaceState(windowIDs: ["closing"]), SpaceState(), SpaceState(windowIDs: ["b"])])
    state.reconcile(windowIDs: ["b"])
    #expect(state.activeSpaceIndex == 2)
    state.reconcile(windowIDs: [])
    #expect(state.activeSpaceIndex == 0)
    #expect(state.displayedSpaceIndices == [0])
    #expect(state.currentSpace.windowIDs.isEmpty)
}

@Test func replacementWindowAndIntentionallyEmptySpaceDoNotTriggerSpaceClosure() {
    var state = WorkspaceState(spaces: [SpaceState(windowIDs: ["a"]), SpaceState(windowIDs: ["closing"])], activeSpaceIndex: 1)
    state.reconcile(windowIDs: ["a", "replacement"])
    #expect(state.activeSpaceIndex == 1)
    #expect(state.focusedWindowID == "replacement")
    state.apply(.goToSpace(index: 5))
    state.reconcile(windowIDs: ["a", "replacement"])
    #expect(state.activeSpaceIndex == 5)
}
@testable import StagehandCore

@Test func sharedWindowsHaveIndependentOrderAndWidth() {
    var state = WorkspaceState()
    state.reconcile(windowIDs: ["t3", "browser", "terminal"])
    state.focus(windowID: "t3")
    state.setWidthFraction(0.7, for: "t3")
    #expect(state.apply(.shareToSpace(index: 1)) == true)
    state.apply(.goToSpace(index: 1))
    state.reconcile(windowIDs: ["t3", "browser", "terminal", "notes"])
    state.focus(windowID: "t3")
    state.apply(.reorderNext)
    state.setWidthFraction(0.4, for: "t3")

    #expect(state.spaces[0].windowIDs == ["t3", "browser", "terminal"])
    #expect(state.spaces[1].windowIDs == ["notes", "t3"])
    #expect(state.spaces[0].tileWidthFraction(containing: "t3") == 0.7)
    #expect(state.spaces[1].tileWidthFraction(containing: "t3") == 0.4)
    #expect(state.apply(.shareToSpace(index: 0)) == false)
}

@Test func aSpecificWindowCanBeSharedWithoutChangingFocus() {
    var state = WorkspaceState(spaces: [
        SpaceState(windowIDs: ["focused", "other"], focusedWindowID: "focused",
                   widthFractions: ["other": 0.6]),
        SpaceState()
    ])

    let shared = state.share(windowID: "other", toSpace: 1)
    #expect(shared)
    #expect(state.spaces[1].windowIDs == ["other"])
    #expect(state.spaces[1].tileWidthFraction(containing: "other") == 0.6)
    #expect(state.focusedWindowID == "focused")
    let sharedMissing = state.share(windowID: "missing", toSpace: 1)
    let sharedAgain = state.share(windowID: "other", toSpace: 1)
    #expect(!sharedMissing)
    #expect(!sharedAgain)
}

@Test func reconcileDoesNotRestoreMovedWindowsAndDeletesAllClosedMemberships() {
    var state = WorkspaceState()
    state.reconcile(windowIDs: ["a", "b", "c"])
    state.focus(windowID: "b")
    state.apply(.moveToSpace(index: 1, follow: false))
    state.reconcile(windowIDs: ["a", "b", "c", "d"])
    #expect(state.currentSpace.windowIDs == ["a", "c", "d"])
    #expect(state.focusedWindowID == "d")
    #expect(state.spaces[1].windowIDs == ["b"])

    state.focus(windowID: "a")
    state.apply(.shareToSpace(index: 1))
    state.reconcile(windowIDs: ["b", "c", "d"])
    #expect(state.spaces.allSatisfy { !$0.windowIDs.contains("a") })
    #expect(state.spaces.allSatisfy { $0.tiles.allSatisfy { !$0.windowIDs.contains("a") } })
    #expect(state.focusedWindowID == "c")
}

@Test func newWindowsAreInsertedAfterFocusAndRepeatedReconcileIsStable() {
    var state = WorkspaceState()
    state.reconcile(windowIDs: ["a", "b", "c"])
    state.focus(windowID: "a")
    state.reconcile(windowIDs: ["a", "b", "c", "new", "new", ""])
    #expect(state.currentSpace.windowIDs == ["a", "new", "b", "c"])
    #expect(state.focusedWindowID == "new")
    let snapshot = state
    state.reconcile(windowIDs: ["c", "new", "a", "b"])
    #expect(state == snapshot)
}

@Test func navigationStopsAtTheDesktopPanelsAndRemembersFocus() {
    var state = WorkspaceState()
    #expect(state.apply(.previousSpace) == false)
    #expect(state.apply(.focusNext) == false)
    state.reconcile(windowIDs: ["a", "b"])
    #expect(state.apply(.focusNext) == true)
    #expect(state.focusedEdge == .end && state.focusedWindowID == nil)
    #expect(state.apply(.focusNext) == false)
    #expect(state.apply(.reorderNext) == false)
    #expect(state.apply(.focusPrevious) == true)
    #expect(state.focusedWindowID == "b" && state.focusedEdge == nil)
    #expect(state.apply(.focusPrevious) == true)
    #expect(state.apply(.focusPrevious) == true)
    #expect(state.focusedEdge == .start && state.focusedWindowID == nil)
    #expect(state.apply(.focusPrevious) == false)
    #expect(state.apply(.focusNext) == true)
    state.apply(.goToSpace(index: 8))
    #expect(state.apply(.nextSpace) == false)
    #expect(state.apply(.goToSpace(index: -1)) == false)
    #expect(state.apply(.goToSpace(index: 9)) == false)
    state.apply(.goToSpace(index: 0))
    #expect(state.focusedWindowID == "a")
}

@Test func movingAndFollowingPreservesWidthAndSelectsMovedWindow() {
    var state = WorkspaceState()
    state.reconcile(windowIDs: ["a", "b"])
    state.setWidthFraction(0.5, for: "b")
    #expect(state.apply(.moveToSpace(index: 2, follow: true)) == true)
    #expect(state.activeSpaceIndex == 2)
    #expect(state.focusedWindowID == "b")
    #expect(state.currentSpace.tileWidthFraction(containing: "b") == 0.5)
    #expect(state.spaces[0].windowIDs == ["a"])
    #expect(state.spaces[0].focusedWindowID == "a")
}

@Test func adjacentMoveFollowsOnlyTheFocusedWindowAndStopsBeforeLeavingAGap() {
    var state = WorkspaceState(spaces: [
        SpaceState(windowIDs: ["focused", "other"], focusedWindowID: "focused",
                   widthFractions: ["focused": 0.55]),
        SpaceState(),
        SpaceState(windowIDs: ["later"])
    ])
    let upAtFirst = state.apply(.moveWindowUpSpace)
    #expect(!upAtFirst)
    let movedDown = state.apply(.moveWindowDownSpace)
    #expect(movedDown)
    #expect(state.activeSpaceIndex == 1)
    #expect(state.focusedWindowID == "focused")
    #expect(state.currentSpace.tileWidthFraction(containing: "focused") == 0.55)
    #expect(state.spaces[0].windowIDs == ["other"])
    let snapshot = state
    let downAlone = state.apply(.moveWindowDownSpace)
    #expect(!downAlone)
    #expect(state == snapshot)
    let movedUp = state.apply(.moveWindowUpSpace)
    #expect(movedUp)
    #expect(state.activeSpaceIndex == 0)
    #expect(state.spaces[0].windowIDs == ["other", "focused"])
}

@Test func adjacentMoveStopsAtLastSpace() {
    var state = WorkspaceState(spaces: [
        SpaceState(), SpaceState(), SpaceState(), SpaceState(), SpaceState(),
        SpaceState(), SpaceState(), SpaceState(),
        SpaceState(windowIDs: ["a", "b"], focusedWindowID: "a")
    ], activeSpaceIndex: 8)
    let pastLast = state.apply(.moveWindowDownSpace)
    #expect(!pastLast)
    #expect(state.currentSpace.windowIDs == ["a", "b"])
}

@Test func movingToExistingMembershipPreservesDestinationOrderAndWidth() {
    var state = WorkspaceState(spaces: [
        SpaceState(windowIDs: ["a", "b"], focusedWindowID: "a", widthFractions: ["a": 0.5]),
        SpaceState(windowIDs: ["c", "a", "d"], focusedWindowID: "c", widthFractions: ["a": 0.8])
    ])
    state.apply(.moveToSpace(index: 1, follow: false))
    #expect(state.spaces[0].windowIDs == ["b"])
    #expect(state.spaces[1].windowIDs == ["c", "a", "d"])
    #expect(state.spaces[1].focusedWindowID == "c")
    #expect(state.spaces[1].tileWidthFraction(containing: "a") == 0.8)
}

@Test func removingMembershipDoesNotOrphanWindow() {
    var state = WorkspaceState()
    state.reconcile(windowIDs: ["a"])
    #expect(state.removeFromCurrentSpace(windowID: "a") == false)
    state.apply(.shareToSpace(index: 1))
    #expect(state.removeFromCurrentSpace(windowID: "a") == true)
    #expect(state.currentSpace.windowIDs.isEmpty)
    #expect(state.focusedWindowID == nil)
    state.reconcile(windowIDs: ["a"])
    #expect(state.currentSpace.windowIDs.isEmpty)
    #expect(state.spaces[1].windowIDs == ["a"])
}

@Test func widthCommandsClampAtTheSupportedLimits() {
    var state = WorkspaceState()
    state.reconcile(windowIDs: ["a"])
    #expect(state.apply(.growWidth) == true)
    #expect(state.currentSpace.tileWidthFraction(containing: "a") == 1)
    #expect(state.apply(.growWidth) == false)
    for _ in 0..<30 { state.apply(.shrinkWidth) }
    #expect(state.currentSpace.tileWidthFraction(containing: "a") == 0.25)
    #expect(state.apply(.shrinkWidth) == false)
    state.apply(.growWidth)
    #expect(state.currentSpace.tileWidthFraction(containing: "a") == 0.3)
    state.setWidthFraction(.infinity, for: "a")
    #expect(state.currentSpace.tileWidthFraction(containing: "a") == 0.95)
    state.setWidthFraction(2, for: "a")
    #expect(state.currentSpace.tileWidthFraction(containing: "a") == 1)
    #expect(state.apply(.growWidth) == false)
    state.setWidthFraction(-10, for: "a")
    #expect(state.currentSpace.tileWidthFraction(containing: "a") == 0.25)
}

@Test func initialWidthsAreClampedAndDoNotOverwriteKnownWindows() {
    var state = WorkspaceState(spaces: [
        SpaceState(windowIDs: ["known"], widthFractions: ["known": 0.5])
    ])

    state.reconcile(
        windowIDs: ["known", "small", "large", "unspecified"],
        initialWidthFractions: ["known": 0.8, "small": 0.1, "large": 1.2]
    )

    #expect(state.currentSpace.tileWidthFraction(containing: "known") == 0.5)
    #expect(state.currentSpace.tileWidthFraction(containing: "small") == 0.25)
    #expect(state.currentSpace.tileWidthFraction(containing: "large") == 1)
    #expect(state.currentSpace.tileWidthFraction(containing: "unspecified") == 0.95)
}

@Test func persistedObsoleteLayoutFieldsAreIgnored() throws {
    let legacy = Data(#"{"maximizeWindows":true,"layoutMode":"monocle","maximumWidthFraction":1,"spaces":[{"tiles":[{"panes":{"pane":{"windowID":"a"}},"widthFraction":0.95},{"panes":{"pane":{"windowID":"b"}},"widthFraction":0.5}]}]}"#.utf8)
    let state = try JSONDecoder().decode(WorkspaceState.self, from: legacy)
    #expect(state.currentSpace.tileWidthFraction(containing: "a") == 0.95)
    #expect(state.currentSpace.tileWidthFraction(containing: "b") == 0.5)
    let saved = try JSONEncoder().encode(state)
    #expect(try JSONDecoder().decode(WorkspaceState.self, from: saved) == state)
    let payload = try #require(JSONSerialization.jsonObject(with: saved) as? [String: Any])
    #expect(payload["layoutMode"] == nil)
    #expect(payload["maximumWidthFraction"] == nil)
    #expect(payload["maximizeWindows"] == nil)
}

@Test func persistenceRoundTripsAndSanitizesInvalidState() throws {
    var original = WorkspaceState()
    original.reconcile(windowIDs: ["a", "b"])
    original.apply(.shareToSpace(index: 4))
    original.apply(.goToSpace(index: 4))
    let data = try JSONEncoder().encode(original)
    #expect(try JSONDecoder().decode(WorkspaceState.self, from: data) == original)

    let invalid = Data(#"{"activeSpaceIndex":100,"spaces":[{"tiles":[{"panes":{"pane":{"windowID":"a"}},"widthFraction":4},{"panes":{"split":{"axis":"horizontal","children":[{"pane":{"windowID":"a"}},{"pane":{"windowID":""}}],"weights":[1,1]}}},{},{"panes":{"pane":{"windowID":"b"}},"widthFraction":-1}],"focusedWindowID":"missing"}]}"#.utf8)
    let restored = try JSONDecoder().decode(WorkspaceState.self, from: invalid)
    #expect(restored.spaces.count == 9)
    #expect(restored.activeSpaceIndex == 8)
    #expect(restored.spaces[0].windowIDs == ["a", "b"])
    #expect(restored.spaces[0].tiles.count == 2)
    #expect(restored.spaces[0].focusedWindowID == "a")
    #expect(restored.spaces[0].tileWidthFraction(containing: "a") == 1)
    #expect(restored.spaces[0].tileWidthFraction(containing: "b") == 0.25)
}

@Test func displayedSpacesContainOnlyOccupiedSpacesAndTheActiveSpace() {
    var state = WorkspaceState()
    #expect(state.displayedSpaceIndices == [0])
    state.reconcile(windowIDs: ["a"])
    state.apply(.shareToSpace(index: 4))
    #expect(state.displayedSpaceIndices == [0, 4])
    state.apply(.goToSpace(index: 8))
    #expect(state.displayedSpaceIndices == [0, 4, 8])
    state.reconcile(windowIDs: [])
    #expect(state.displayedSpaceIndices == [8])
    #expect(state.spaces.count == 9)
    state.apply(.goToSpace(index: 2))
    #expect(state.activeSpaceIndex == 2)
    #expect(state.displayedSpaceIndices == [2])
}

@Test func droppedWindowMovesToFinalIndexWithoutChangingFocusWidthsOrOtherSpaces() {
    var state = WorkspaceState(spaces: [
        SpaceState(windowIDs: ["a", "b", "c", "d"], focusedWindowID: "b",
                   widthFractions: ["a": 0.3, "b": 0.5, "c": 0.7, "d": 0.95]),
        SpaceState(windowIDs: ["c", "a", "b"], focusedWindowID: "c",
                   widthFractions: ["a": 0.8, "b": 0.4, "c": 0.6])
    ])
    let widths = Dictionary(uniqueKeysWithValues: ["a", "b", "c", "d"].map { ($0, state.currentSpace.tileWidthFraction(containing: $0)) })
    let otherSpaces = Array(state.spaces.dropFirst())

    #expect(state.reorderWindow(windowID: "b", to: 3) == true)
    #expect(state.currentSpace.windowIDs == ["a", "c", "d", "b"])
    #expect(state.focusedWindowID == "b")
    #expect(state.reorderWindow(windowID: "d", to: 0) == true)
    #expect(state.currentSpace.windowIDs == ["d", "a", "c", "b"])
    #expect(state.focusedWindowID == "b")
    #expect(widths.allSatisfy { state.currentSpace.tileWidthFraction(containing: $0.key) == $0.value })
    #expect(Array(state.spaces.dropFirst()) == otherSpaces)
}

@Test func droppedWindowClampsIndexAndIgnoresUnknownOrUnchangedTargets() {
    var state = WorkspaceState()
    #expect(state.reorderWindow(windowID: "missing", to: 0) == false)
    state.reconcile(windowIDs: ["a", "b", "c"])
    #expect(state.reorderWindow(windowID: "b", to: .max) == true)
    #expect(state.currentSpace.windowIDs == ["a", "c", "b"])
    #expect(state.reorderWindow(windowID: "b", to: .min) == true)
    #expect(state.currentSpace.windowIDs == ["b", "a", "c"])

    let snapshot = state
    #expect(state.reorderWindow(windowID: "missing", to: 1) == false)
    #expect(state.reorderWindow(windowID: "b", to: 0) == false)
    #expect(state == snapshot)

    state.apply(.goToSpace(index: 1))
    #expect(state.reorderWindow(windowID: "b", to: 0) == false)
    #expect(state.currentSpace.windowIDs.isEmpty)
    #expect(state.spaces[0] == snapshot.spaces[0])
}

@Test func settingsCanReorderAnInactiveSpaceWithoutActivatingIt() {
    var state = WorkspaceState(spaces: [
        SpaceState(windowIDs: ["active"]),
        SpaceState(windowIDs: ["one", "two", "three"], focusedWindowID: "two")
    ])

    let reordered = state.reorderWindow(windowID: "three", to: 0, inSpace: 1)
    #expect(reordered)
    #expect(state.spaces[1].windowIDs == ["three", "one", "two"])
    #expect(state.spaces[1].focusedWindowID == "two")
    #expect(state.activeSpaceIndex == 0)
}

@Test func settingsMembershipActionsUseTheirSelectedSourceSpace() {
    var state = WorkspaceState(spaces: [
        SpaceState(windowIDs: ["active"]),
        SpaceState(windowIDs: ["one", "shared"], widthFractions: ["one": 0.4, "shared": 0.6]),
        SpaceState(windowIDs: ["shared"])
    ])

    let shared = state.share(windowID: "one", fromSpace: 1, toSpace: 3)
    #expect(shared)
    #expect(state.spaces[3].windowIDs == ["one"])
    #expect(state.spaces[3].tileWidthFraction(containing: "one") == 0.4)
    let moved = state.move(windowID: "shared", fromSpace: 1, toSpace: 2)
    #expect(moved)
    #expect(state.spaces[1].windowIDs == ["one"])
    #expect(state.spaces[2].windowIDs == ["shared"])
    #expect(state.activeSpaceIndex == 0)

    let focused = state.focus(windowID: "one", inSpace: 1)
    #expect(focused)
    #expect(state.activeSpaceIndex == 1)
    #expect(state.focusedWindowID == "one")
}

@Test func widthPresetShortcutsStepThroughThePresetsAndWrap() {
    var state = WorkspaceState()
    state.reconcile(windowIDs: ["a"])
    #expect(state.currentSpace.tileWidthFraction(containing: "a") == 0.95)
    #expect(state.apply(.nextWidthPreset) == true)
    #expect(state.currentSpace.tileWidthFraction(containing: "a") == 1)
    #expect(state.apply(.nextWidthPreset) == true)
    #expect(state.currentSpace.tileWidthFraction(containing: "a") == 0.5)
    #expect(state.apply(.nextWidthPreset) == true)
    #expect(state.currentSpace.tileWidthFraction(containing: "a") == 0.75)
    #expect(state.apply(.previousWidthPreset) == true)
    #expect(state.currentSpace.tileWidthFraction(containing: "a") == 0.5)
    #expect(state.apply(.previousWidthPreset) == true)
    #expect(state.currentSpace.tileWidthFraction(containing: "a") == 1)
}

@Test func widthPresetShortcutsUseTheSuppliedPresetsAndIgnoreUnusableValues() {
    var state = WorkspaceState()
    state.reconcile(windowIDs: ["a"])
    let presets = [0.6, .nan, 0.4, 2.0, 0.6]
    #expect(SpaceState.normalizedWidthPresets(presets) == [0.4, 0.6, 1.0])
    #expect(state.apply(.nextWidthPreset, widthPresets: presets) == true)
    #expect(state.currentSpace.tileWidthFraction(containing: "a") == 1)
    #expect(state.apply(.nextWidthPreset, widthPresets: presets) == true)
    #expect(state.currentSpace.tileWidthFraction(containing: "a") == 0.4)
    #expect(state.apply(.previousWidthPreset, widthPresets: presets) == true)
    #expect(state.currentSpace.tileWidthFraction(containing: "a") == 1)
    // A width within half a percent of a preset counts as that preset.
    state.setWidthFraction(0.604, for: "a")
    #expect(state.apply(.nextWidthPreset, widthPresets: presets) == true)
    #expect(state.currentSpace.tileWidthFraction(containing: "a") == 1)
    #expect(SpaceState.normalizedWidthPresets([]) == SpaceState.defaultWidthPresets)
    #expect(SpaceState.normalizedWidthPresets([.infinity]) == SpaceState.defaultWidthPresets)
}

@Test func widthPresetShortcutsDoNothingWithoutAFocusedWindowOrWithASinglePresetAlreadyApplied() {
    var state = WorkspaceState()
    #expect(state.apply(.nextWidthPreset) == false)
    state.reconcile(windowIDs: ["a"])
    state.setWidthFraction(0.5, for: "a")
    #expect(state.apply(.nextWidthPreset, widthPresets: [0.5]) == false)
    #expect(state.apply(.previousWidthPreset, widthPresets: [0.5]) == false)
}

@Test func shareUpOrDownAddsTheFocusedWindowToTheNeighboringSpaceWithoutFollowing() {
    var state = WorkspaceState()
    state.reconcile(windowIDs: ["a", "b"])
    #expect(state.apply(.shareWindowUpSpace) == false)
    #expect(state.apply(.shareWindowDownSpace) == true)
    #expect(state.activeSpaceIndex == 0)
    #expect(state.spaces[1].windowIDs == [state.focusedWindowID!])
    #expect(state.apply(.shareWindowDownSpace) == false)
    state.apply(.goToSpace(index: 1))
    #expect(state.apply(.shareWindowUpSpace) == false)
}

// MARK: - Desktop panels

@Test func aWindowOpenedOnADesktopPanelTakesThatEndOfTheRibbon() {
    var state = WorkspaceState(spaces: [SpaceState(windowIDs: ["a", "b"], focusedWindowID: "b")])
    state.apply(.focusNext)
    state.reconcile(windowIDs: ["a", "b", "end"])
    #expect(state.currentSpace.windowIDs == ["a", "b", "end"])
    #expect(state.focusedWindowID == "end" && state.focusedEdge == nil)

    state.focus(windowID: "a")
    state.apply(.focusPrevious)
    #expect(state.focusedEdge == .start)
    state.reconcile(windowIDs: ["a", "b", "end", "start"])
    #expect(state.currentSpace.windowIDs == ["start", "a", "b", "end"])
    #expect(state.focusedWindowID == "start")
}

@Test func aWindowRestoredFromTheDockOnADesktopPanelTakesThatEnd() {
    var state = WorkspaceState(spaces: [SpaceState(windowIDs: ["a", "b", "c"], focusedWindowID: "a")])
    state.apply(.focusPrevious)
    let stepped1 = state.placeAfterFocused(windowID: "b", inSpace: 0)
    #expect(stepped1)
    #expect(state.currentSpace.windowIDs == ["b", "a", "c"])
    #expect(state.focusedWindowID == "b")
}

@Test func aDesktopPanelKeepsFocusWhileWindowsComeAndGoUntilTheSpaceEmpties() {
    var state = WorkspaceState(spaces: [SpaceState(windowIDs: ["a", "b"], focusedWindowID: "b"),
                                        SpaceState(windowIDs: ["c"])])
    state.apply(.focusNext)
    state.share(windowID: "c", fromSpace: 1, toSpace: 0)
    #expect(state.currentSpace.windowIDs == ["a", "b", "c"])
    #expect(state.focusedEdge == .end)
    state.reconcile(windowIDs: ["b", "c"])
    #expect(state.focusedEdge == .end && state.focusedWindowID == nil)
    state.reconcile(windowIDs: [])
    #expect(state.currentSpace.windowIDs.isEmpty && state.focusedEdge == nil)
}

@Test func aDesktopPanelIsSavedAsTheWindowBesideIt() throws {
    var state = WorkspaceState(spaces: [SpaceState(windowIDs: ["a", "b"], focusedWindowID: "b")])
    state.apply(.focusNext)
    let decoded = try JSONDecoder().decode(WorkspaceState.self, from: JSONEncoder().encode(state))
    #expect(decoded.focusedWindowID == "b" && decoded.focusedEdge == nil)
}

@Test func steppingDownPastTheLastOccupiedSpaceOpensOneEmptySpace() {
    var state = WorkspaceState(spaces: [SpaceState(windowIDs: ["a"]), SpaceState(), SpaceState(windowIDs: ["b"])])
    let stepped2 = state.apply(.nextSpace)
    #expect(stepped2 && state.activeSpaceIndex == 2)
    let stepped3 = state.apply(.nextSpace)
    #expect(stepped3 && state.activeSpaceIndex == 3)
    #expect(state.currentSpace.windowIDs.isEmpty)
    let stepped4 = state.apply(.nextSpace)
    #expect(stepped4 == false)
    let stepped5 = state.apply(.previousSpace)
    #expect(stepped5 && state.activeSpaceIndex == 2)
    #expect(state.displayedSpaceIndices == [0, 2])

    var full = WorkspaceState(spaces: (0..<WorkspaceState.spaceCount).map { SpaceState(windowIDs: ["w\($0)"]) },
                              activeSpaceIndex: WorkspaceState.spaceCount - 1)
    let stepped6 = full.apply(.nextSpace)
    #expect(stepped6 == false)
}

@Test func enteringATileFromTheEndPanelTakesItsFacingPane() {
    var state = WorkspaceState(spaces: [SpaceState(tiles: [
        Tile(windowID: "a", widthFraction: 0.5),
        Tile(panes: .h(.v(.p("b"), .p("c")), .p("d")), activeWindowID: "c")
    ], focusedWindowID: "d")])
    let stepped7 = state.apply(.focusNext)
    #expect(stepped7 && state.focusedEdge == .end)
    let steppedUp = state.apply(.focusPaneAbove)
    let steppedDown = state.apply(.focusPaneBelow)
    #expect(!steppedUp && !steppedDown)
    let stepped9 = state.apply(.focusPrevious)
    #expect(stepped9 && state.focusedWindowID == "d")
}
