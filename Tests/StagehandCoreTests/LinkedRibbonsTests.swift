import Testing
@testable import StagehandCore

private func space(_ ids: [String], focused: String) -> SpaceState {
    SpaceState(windowIDs: ids, focusedWindowID: focused)
}

private func focusedTiles(_ state: WorkspaceState) -> [Int?] {
    state.spaces.prefix(2).map(\.focusedTileIndex)
}

@Test func linkedRibbonsStepTogetherAndEachStopsAtItsOwnEnd() {
    var state = WorkspaceState(spaces: [
        space(["a0", "a1", "a2", "a3"], focused: "a3"),
        space(["b0", "b1", "b2"], focused: "b2")
    ], activeSpaceIndex: 0)
    #expect(focusedTiles(state) == [3, 2])

    for expected in [[2, 1], [1, 0], [0, 0]] as [[Int?]] {
        let before = state
        let stateApplied = state.apply(.focusPrevious)
        #expect(stateApplied)
        state.stepOtherRibbons(by: state.ribbonStep(since: before) ?? 0)
        #expect(focusedTiles(state) == expected)
    }
}

@Test func aStepInsideATileOrToAnotherSpaceIsNotARibbonStep() {
    let tile = Tile(panes: .split(axis: .horizontal, children: [.pane(windowID: "a"), .pane(windowID: "b")],
                                  weights: [1, 1]))
    let before = WorkspaceState(spaces: [
        SpaceState(tiles: [tile, Tile(windowID: "c")], focusedWindowID: "a"),
        space(["d"], focused: "d")
    ])
    var withinTile = before
    let withinTileApplied = withinTile.apply(.focusNext)
    #expect(withinTileApplied)
    #expect(withinTile.focusedWindowID == "b")
    #expect(withinTile.ribbonStep(since: before) == nil)

    var acrossSpaces = before
    let acrossSpacesApplied = acrossSpaces.apply(.goToSpace(index: 1))
    #expect(acrossSpacesApplied)
    #expect(acrossSpaces.ribbonStep(since: before) == nil)
}

@Test func steppingOtherRibbonsFocusesTheTargetTilesActivePaneAndSkipsEmptySpaces() {
    let tile = Tile(panes: .split(axis: .vertical, children: [.pane(windowID: "b1"), .pane(windowID: "b2")],
                                  weights: [1, 1]), activeWindowID: "b2")
    var state = WorkspaceState(spaces: [
        space(["a0", "a1"], focused: "a0"),
        SpaceState(tiles: [Tile(windowID: "b0"), tile], focusedWindowID: "b0")
    ])
    state.stepOtherRibbons(by: 1)
    #expect(state.spaces[0].focusedWindowID == "a0")
    #expect(state.spaces[1].focusedWindowID == "b2")
    #expect(state.spaces[2].focusedWindowID == nil)
}
