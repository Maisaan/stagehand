import Testing
@testable import StagehandCore

private func space(_ ids: [String], focused: String, anchor: DisplayID? = nil) -> SpaceState {
    SpaceState(tiles: SpaceState(windowIDs: ids).tiles, focusedWindowID: focused, displayAnchor: anchor)
}

private func focusedSlots(_ state: WorkspaceState) -> [Int?] {
    state.spaces.prefix(2).map(\.focusedRibbonSlot)
}

@Test func linkedRibbonsStepTogetherAndEachStopsAtItsOwnStartPanel() {
    var state = WorkspaceState(spaces: [
        space(["a0", "a1", "a2", "a3"], focused: "a3"),
        space(["b0", "b1", "b2"], focused: "b2")
    ])
    for expected in [[2, 1], [1, 0], [0, -1], [-1, -1]] as [[Int?]] {
        let stepped = state.stepRibbon(by: -1, linked: true)
        #expect(stepped)
        #expect(focusedSlots(state) == expected)
    }
    let steppedPastBothEnds = state.stepRibbon(by: -1, linked: true)
    #expect(!steppedPastBothEnds)
}

@Test func atTheActiveRibbonsEndTheOtherRibbonsStillStep() {
    var state = WorkspaceState(spaces: [
        space(["a0", "a1", "a2"], focused: "a1"),
        space(["b0", "b1", "b2", "b3"], focused: "b3")
    ])
    for expected in [[0, 2], [-1, 1], [-1, 0], [-1, -1]] as [[Int?]] {
        let stepped = state.stepRibbon(by: -1, linked: true)
        #expect(stepped)
        #expect(focusedSlots(state) == expected)
    }
    #expect(state.activeSpaceIndex == 0)
}

@Test func unlinkedRibbonsStepAlone() {
    var state = WorkspaceState(spaces: [space(["a0", "a1"], focused: "a1"), space(["b0", "b1"], focused: "b1")])
    let stepped = state.stepRibbon(by: -1, linked: false)
    #expect(stepped)
    #expect(focusedSlots(state) == [0, 1])
    let steppedOntoPanel = state.stepRibbon(by: -1, linked: false)
    #expect(steppedOntoPanel)
    #expect(focusedSlots(state) == [-1, 1])
    let steppedPastPanel = state.stepRibbon(by: -1, linked: false)
    #expect(!steppedPastPanel)
}

@Test func aStepInsideATileDoesNotStepTheOtherRibbons() {
    let tile = Tile(panes: .split(axis: .horizontal, children: [.pane(windowID: "a"), .pane(windowID: "b")],
                                  weights: [1, 1]))
    var state = WorkspaceState(spaces: [
        SpaceState(tiles: [tile, Tile(windowID: "c")], focusedWindowID: "a"),
        space(["d0", "d1"], focused: "d0")
    ])
    let stepped = state.stepRibbon(by: 1, linked: true)
    #expect(stepped)
    #expect(state.focusedWindowID == "b")
    #expect(state.spaces[1].focusedWindowID == "d0")
}

@Test func keysCrossToTheNextDisplayPastThePanelBeforeLinkedRibbonsStep() {
    let builtIn = DisplayID(rawValue: "BUILT-IN")
    let external = DisplayID(rawValue: "EXTERNAL")
    var state = WorkspaceState(spaces: [
        space(["a0", "a1"], focused: "a1"),
        space(["b0", "b1"], focused: "b1", anchor: external)
    ])
    state.setDisplays([builtIn, external], fallback: builtIn)
    let steppedOntoPanels = state.stepRibbon(by: 1, linked: true, crossingDisplays: { _ in nil })
    #expect(steppedOntoPanels)
    #expect(focusedSlots(state) == [2, 2])
    let crossed = state.stepRibbon(by: 1, linked: true, crossingDisplays: { _ in nil })
    #expect(crossed)
    #expect(state.activeSpaceIndex == 1)
    #expect(focusedSlots(state) == [2, 2])
}

@Test func steppingOtherRibbonsFocusesTheTargetTilesActivePaneAndSkipsEmptySpaces() {
    let tile = Tile(panes: .split(axis: .vertical, children: [.pane(windowID: "b1"), .pane(windowID: "b2")],
                                  weights: [1, 1]), activeWindowID: "b2")
    var state = WorkspaceState(spaces: [
        space(["a0", "a1"], focused: "a0"),
        SpaceState(tiles: [Tile(windowID: "b0"), tile], focusedWindowID: "b0")
    ])
    let stepped = state.stepRibbon(by: 1, linked: true)
    #expect(stepped)
    #expect(state.spaces[1].focusedWindowID == "b2")
    #expect(state.spaces[2].focusedWindowID == nil)
}
