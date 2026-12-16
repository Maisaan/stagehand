import CoreGraphics
import Foundation
import Testing
@testable import StagehandCore
import StagehandTestSupport

// MARK: - Tile operations

@Test func aLoneWindowJoinsTheNeighboringTileAtItsFacingEdgeAndKeepsFocus() {
    var state = WorkspaceState.stacked([["a"], ["b", "c"], ["d"]], focus: "d", widths: [0.5, 0.6, 0.3])
    #expect(state.moveFocusedWindowSideways(by: -1) == true)
    #expect(state.currentSpace.tiles.map(\.panes) == [.p("a"), .h(.v(.p("b"), .p("c")), .p("d"))])
    #expect(state.focusedWindowID == "d")
    #expect(state.currentSpace.tiles[1].activeWindowID == "d")
    #expect(abs(state.currentSpace.tileWidthFraction(containing: "d") - 0.9) < 1e-9)

    var edge = WorkspaceState.stacked([["a"], ["b"]], focus: "a", widths: [0.7, 0.6])
    #expect(edge.moveFocusedWindowSideways(by: -1) == false)
    #expect(edge.moveFocusedWindowSideways(by: 1) == true)
    #expect(edge.currentSpace.tiles.map(\.panes) == [.h(.p("a"), .p("b"))])
    #expect(edge.currentSpace.tiles[0].id == "b")
    // A join's width is the sum of both, up to the whole display.
    #expect(edge.currentSpace.tileWidthFraction(containing: "a") == 1)
}

@Test func aWindowSwapsWithinItsTileThenLeavesAtTheEdge() {
    let row = Tile(panes: .h(.p("b"), .p("c"), .p("d")), widthFraction: 0.6)
    var state = WorkspaceState(spaces: [SpaceState(tiles: [Tile(windowID: "a", widthFraction: 0.5), row,
                                                           Tile(windowID: "e", widthFraction: 0.8)],
                                                   focusedWindowID: "c")])
    #expect(state.moveFocusedWindowSideways(by: 1) == true)
    #expect(state.currentSpace.tiles[1].panes == .h(.p("b"), .p("d"), .p("c")))
    #expect(state.focusedWindowID == "c")

    #expect(state.moveFocusedWindowSideways(by: 1) == true)
    #expect(state.currentSpace.tiles.map(\.windowIDs) == [["a"], ["b", "d"], ["c"], ["e"]])
    #expect(state.focusedWindowID == "c")
    #expect(state.currentSpace.tileWidthFraction(containing: "c") == 0.25)
    // The tile remembers the pane that took the leaver's place.
    #expect(state.currentSpace.tiles[1].activeWindowID == "d")

    #expect(state.moveFocusedWindowSideways(by: -1) == true)
    #expect(state.currentSpace.tiles[1].panes == .h(.p("b"), .p("d"), .p("c")))
    #expect(abs(state.currentSpace.tileWidthFraction(containing: "c") - 0.85) < 1e-9)

    // A stacked window has no pane beside it, so it leaves with the stack's width.
    var stack = WorkspaceState.stacked([["a"], ["b", "c"]], focus: "c", widths: [0.5, 0.6])
    #expect(stack.moveFocusedWindowSideways(by: -1) == true)
    #expect(stack.currentSpace.tiles.map(\.windowIDs) == [["a"], ["c"], ["b"]])
    #expect(stack.currentSpace.tileWidthFraction(containing: "c") == 0.6)
}

@Test func aWindowSwapsVerticallyAndStopsAtTheEdge() {
    var state = WorkspaceState(spaces: [SpaceState(tiles: [
        Tile(panes: .v(.h(.p("a"), .p("b")), .h(.p("c"), .p("d")), weights: [2, 1]))
    ], focusedWindowID: "b")])
    #expect(state.moveFocusedWindowVertically(by: -1) == false)
    #expect(state.moveFocusedWindowVertically(by: 1) == true)
    #expect(state.currentSpace.tiles[0].panes == .v(.h(.p("a"), .p("d")), .h(.p("c"), .p("b")), weights: [2, 1]))
    #expect(state.focusedWindowID == "b")
    #expect(state.moveFocusedWindowVertically(by: 1) == false)
}

@Test func tileIDsStayWithTheTileAndStayUnique() {
    var state = WorkspaceState.stacked([["a"], ["b"]], focus: "b")
    #expect(state.moveFocusedWindowSideways(by: -1) == true)
    #expect(state.currentSpace.tiles.map(\.id) == ["a"])
    state.focus(windowID: "a")
    // The founder leaves; the tile keeps its ID and the leaver gets a new one.
    #expect(state.moveFocusedWindowSideways(by: -1) == true)
    #expect(state.currentSpace.tiles.map(\.id) == ["a#2", "a"])
    #expect(state.currentSpace.tiles.map(\.windowIDs) == [["a"], ["b"]])
}

@Test func memberFocusMovesWithinTheTileWithoutWrapping() {
    var state = WorkspaceState.stacked([["a"], ["b", "c", "d"]], focus: "c")
    #expect(state.focusPane(direction: .up) == true)
    #expect(state.focusedWindowID == "b")
    #expect(state.focusPane(direction: .up) == false)
    #expect(state.focusPane(direction: .down) == true)
    #expect(state.focusPane(direction: .down) == true)
    #expect(state.focusedWindowID == "d")
    #expect(state.focusPane(direction: .down) == false)
    var single = WorkspaceState.stacked([["a"], ["b"]], focus: "a")
    #expect(single.focusPane(direction: .down) == false)
}

@Test func horizontalFocusEntersTheRememberedMemberAndReorderMovesWholeTiles() {
    var state = WorkspaceState.stacked([["a"], ["b", "c", "d"], ["e"]], focus: "c")
    state.apply(.focusPrevious)
    #expect(state.focusedWindowID == "a")
    state.apply(.focusNext)
    #expect(state.focusedWindowID == "c")
    state.apply(.focusNext)
    state.apply(.focusPrevious)
    #expect(state.focusedWindowID == "c")

    #expect(state.apply(.reorderNext) == true)
    #expect(state.currentSpace.tiles.map(\.windowIDs) == [["a"], ["e"], ["b", "c", "d"]])
    #expect(state.reorderWindow(windowID: "d", to: 0) == true)
    #expect(state.currentSpace.tiles.map(\.windowIDs) == [["b", "c", "d"], ["a"], ["e"]])
    #expect(state.focusedWindowID == "c")
}

@Test func widthBelongsToTheTile() {
    var state = WorkspaceState.stacked([["a", "b"], ["c"]], focus: "b", widths: [0.5, 0.7])
    #expect(state.setWidthFraction(0.8, for: "a") == true)
    #expect(state.currentSpace.tileWidthFraction(containing: "b") == 0.8)
    state.apply(.growWidth)
    #expect(state.currentSpace.tileWidthFraction(containing: "a") == 0.85)
    #expect(state.currentSpace.tileWidthFraction(containing: "c") == 0.7)
}

@Test func aClosedFocusedMemberHandsFocusToATileMate() {
    var state = WorkspaceState.stacked([["a"], ["b", "c", "d"], ["e"]], focus: "c")
    state.reconcile(windowIDs: ["a", "b", "d", "e"])
    #expect(state.focusedWindowID == "d")
    state.reconcile(windowIDs: ["a", "b", "e"])
    #expect(state.focusedWindowID == "b")
    state.reconcile(windowIDs: ["a", "e"])
    // A window alone in its tile hands focus to the next tile's active member.
    #expect(state.focusedWindowID == "e")
    #expect(state.currentSpace.tiles.map(\.windowIDs) == [["a"], ["e"]])

    // Removing a tile's remembered member moves the memory, not the focus.
    var remembered = WorkspaceState.stacked([["a"], ["b", "c"]], focus: "a")
    remembered.focus(windowID: "c")
    remembered.focus(windowID: "a")
    remembered.reconcile(windowIDs: ["a", "b"])
    #expect(remembered.focusedWindowID == "a")
    #expect(remembered.currentSpace.tiles[1].activeWindowID == "b")
}

@Test func newAndRestoredWindowsBecomeTheirOwnTileAfterTheFocusedTile() {
    var state = WorkspaceState.stacked([["a", "b"], ["c"]], focus: "a")
    state.reconcile(windowIDs: ["a", "b", "c", "new"])
    #expect(state.currentSpace.tiles.map(\.windowIDs) == [["a", "b"], ["new"], ["c"]])
    #expect(state.focusedWindowID == "new")

    var restored = WorkspaceState.stacked([["a", "b"], ["c"]], focus: "c")
    #expect(restored.placeAfterFocused(windowID: "a", inSpace: 0) == true)
    #expect(restored.currentSpace.tiles.map(\.windowIDs) == [["b"], ["c"], ["a"]])
    #expect(restored.focusedWindowID == "a")

    var sameStack = WorkspaceState.stacked([["a", "b", "c"]], focus: "a")
    #expect(sameStack.placeAfterFocused(windowID: "c", inSpace: 0) == true)
    #expect(sameStack.currentSpace.tiles.map(\.windowIDs) == [["a", "b"], ["c"]])
    #expect(sameStack.currentSpace.tiles[0].activeWindowID == "a")
}

@Test func stackCompositionIsPerSpace() {
    var state = WorkspaceState.stacked([["a", "b"]], focus: "a")
    #expect(state.apply(.shareToSpace(index: 1)) == true)
    #expect(state.spaces[1].tiles.map(\.windowIDs) == [["a"]])
    #expect(state.apply(.moveToSpace(index: 2, follow: false)) == true)
    #expect(state.spaces[0].tiles.map(\.windowIDs) == [["b"]])
    #expect(state.spaces[2].tiles.map(\.windowIDs) == [["a"]])
    #expect(state.focusedWindowID == "b")
}

@Test func tilesRoundTripAndMalformedTilesAreRepaired() throws {
    let state = WorkspaceState(spaces: [SpaceState(tiles: [
        Tile(id: "left", stacking: ["a", "b"], widthFraction: 0.6, activeWindowID: "b", weights: [2, 1]),
        Tile(stacking: ["c"])
    ], focusedWindowID: "c")])
    let data = try JSONEncoder().encode(state)
    #expect(try JSONDecoder().decode(WorkspaceState.self, from: data) == state)
    let payload = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let space = try #require((payload["spaces"] as? [[String: Any]])?.first)
    #expect(space["windowIDs"] == nil)

    let tile = try #require((space["tiles"] as? [[String: Any]])?.first)
    #expect(tile["windowIDs"] == nil)
    #expect(tile["panes"] != nil)

    // Two tiles with ID x; the first repeats b, has an empty ID, a bad weight, a
    // one-child split and a nested split along its parent's axis; the second
    // repeats b from the first.
    let repairable = Data(#"""
        {"spaces":[{"tiles":[
          {"id":"x","activeWindowID":"z","panes":{"split":{"axis":"vertical","weights":[-1,2,1],"children":[
            {"pane":{"windowID":"a"}},
            {"split":{"axis":"vertical","weights":[1,3],"children":[{"pane":{"windowID":"b"}},{"pane":{"windowID":"b"}}]}},
            {"split":{"axis":"horizontal","weights":[5],"children":[{"pane":{"windowID":""}}]}}]}}},
          {"id":"x","panes":{"split":{"axis":"horizontal","weights":[1,4],"children":[
            {"pane":{"windowID":"b"}},{"pane":{"windowID":"c"}}]}}}],
          "focusedWindowID":"c","displayAnchor":"UUID-1"}],
         "shownSpaceIndices":{"UUID-2":3,"UUID-3":12}}
        """#.utf8)
    let decoded = try JSONDecoder().decode(WorkspaceState.self, from: repairable)
    let repaired = decoded.currentSpace
    #expect(repaired.tiles.map(\.id) == ["x", "x#2"])
    #expect(repaired.tiles.map(\.panes) == [.v(.p("a"), .p("b"), weights: [1, 2]), .p("c")])
    #expect(repaired.tiles[0].activeWindowID == "a")
    #expect(repaired.focusedWindowID == "c")
    #expect(repaired.displayAnchor == DisplayID(rawValue: "UUID-1"))
    #expect(decoded.shownSpaceIndices == [DisplayID(rawValue: "UUID-2"): 3])
}
