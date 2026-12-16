import AppKit
@testable import StagehandCore
import Testing
@testable import Stagehand
@testable import StagehandPlatform
import StagehandTestSupport

// These build multi-pane states directly and drive the paths that must keep them intact.

// MARK: - Ribbon motion

@Test func focusMovingWithinATileDoesNotSlideTheRibbon() {
    let before = WorkspaceState.stacked([["a"], ["b", "c"]], focus: "b")
    var below = before
    below.focus(windowID: "c")
    #expect(!shouldSlideRibbon(from: before, to: below, source: .managed, hadPreview: false, reduceMotion: false))
    // A gesture preview moved the windows, so they still slide back.
    #expect(shouldSlideRibbon(from: before, to: below, source: .managed, hadPreview: true, reduceMotion: false))
    var across = before
    across.focus(windowID: "a")
    #expect(shouldSlideRibbon(from: before, to: across, source: .managed, hadPreview: false, reduceMotion: false))
    // A join keeps focus on the moved window: it snaps, as any unchanged focus does.
    var joined = WorkspaceState.stacked([["a"], ["b"]], focus: "a")
    joined.moveFocusedWindowSideways(by: 1)
    #expect(!shouldSlideRibbon(from: WorkspaceState.stacked([["a"], ["b"]], focus: "a"), to: joined, source: .managed,
                               hadPreview: false, reduceMotion: false))
    // Leaving a tile and entering another member's tile is not within one tile.
    var split = WorkspaceState.stacked([["a", "b"], ["c"]], focus: "a")
    split.expel(windowID: "a", toward: 1, inSpace: 0)
    split.focus(windowID: "b")
    #expect(shouldSlideRibbon(from: WorkspaceState.stacked([["a", "b"], ["c"]], focus: "a"), to: split, source: .managed,
                              hadPreview: false, reduceMotion: false))
}

// MARK: - Drops

@Test func aDropAmongLoneWindowsLandsWhereItAlwaysDid() {
    for seed in UInt64(0)..<500 {
        var generator = SeededGenerator(seed: seed)
        let ids = (0..<Int.random(in: 1...6, using: &generator)).map { "w\($0)" }
        let space = SpaceState(windowIDs: ids, focusedWindowID: ids.first)
        let placements = (ids + ["gone"]).map { id in
            WindowPlacement(windowID: id, frame: CGRect(x: CGFloat(Int.random(in: -500...2_000, using: &generator)),
                                                        y: 0, width: CGFloat(Int.random(in: 1...900, using: &generator)),
                                                        height: 300),
                            isVisible: true, isFocused: false)
        }
        let dragged = ids.randomElement(using: &generator)!
        let midX = CGFloat(Int.random(in: -500...2_500, using: &generator)) + 0.5
        let old = placements.filter { $0.windowID != dragged && $0.frame.midX < midX }.count
        #expect(dropTileIndex(windowID: dragged, droppedMidX: midX, placements: placements, space: space) == old,
                "seed \(seed)")
    }
}

@Test func aStackCountsAsOneTileForADrop() {
    let space = WorkspaceState.stacked([["a"], ["b", "c"], ["d"]], focus: "a").currentSpace
    let placements = [
        WindowPlacement(windowID: "a", frame: CGRect(x: 0, y: 0, width: 100, height: 700), isVisible: true, isFocused: true),
        WindowPlacement(windowID: "b", frame: CGRect(x: 110, y: 0, width: 200, height: 340), isVisible: true, isFocused: false),
        WindowPlacement(windowID: "c", frame: CGRect(x: 110, y: 350, width: 150, height: 350), isVisible: true, isFocused: false),
        WindowPlacement(windowID: "d", frame: CGRect(x: 320, y: 0, width: 100, height: 700), isVisible: true, isFocused: false)
    ]
    // Right of the stack's center (210), left of d's (370).
    #expect(dropTileIndex(windowID: "a", droppedMidX: 300, placements: placements, space: space) == 1)
    #expect(dropTileIndex(windowID: "a", droppedMidX: 200, placements: placements, space: space) == 0)
    #expect(dropTileIndex(windowID: "c", droppedMidX: 500, placements: placements, space: space) == 3)
}

// MARK: - Resizes

private func resize(_ tile: Tile, _ windowID: String, frames: [String: CGRect], to observed: CGRect,
                    minimumHeights: [String: CGFloat] = [:]) -> [PaneResize] {
    paneResize(tile: tile, windowID: windowID, previous: frames[windowID]!, observed: observed,
               frame: { frames[$0] },
               minimumSize: { WindowLayout.minimumTileSize($0, paneGap: 10, minimumWidths: [:],
                                                          minimumHeights: minimumHeights) })
}

private func share(_ resizes: [PaneResize], with neighbor: String) -> Double? {
    for case .shares(let neighborID, let share) in resizes where neighborID == neighbor { return share }
    return nil
}

@Test func aStackedResizeTradesHeightWithTheNeighborOnTheDraggedEdge() throws {
    let tile = Tile(stacking: ["a", "b", "c"])
    let frames: [String: CGRect] = [
        "a": CGRect(x: 0, y: 0, width: 500, height: 200),
        "b": CGRect(x: 0, y: 210, width: 500, height: 300),
        "c": CGRect(x: 0, y: 520, width: 500, height: 200)
    ]
    // Bottom edge down by 100: c gives it.
    let bottom = resize(tile, "b", frames: frames, to: CGRect(x: 0, y: 210, width: 500, height: 400))
    #expect(bottom.count == 1)
    #expect(abs(try #require(share(bottom, with: "c")) - 400.0 / 500) < 1e-9)
    // Top edge up by 100: a gives it.
    let top = resize(tile, "b", frames: frames, to: CGRect(x: 0, y: 110, width: 500, height: 400))
    #expect(abs(try #require(share(top, with: "a")) - 400.0 / 500) < 1e-9)
    // The tile's own top edge is not shared: the tile always fills the height.
    #expect(resize(tile, "a", frames: frames, to: CGRect(x: 0, y: -50, width: 500, height: 250)).isEmpty)
    // The neighbor keeps its known minimum height.
    let floored = resize(tile, "b", frames: frames, to: CGRect(x: 0, y: 210, width: 500, height: 480),
                         minimumHeights: ["c": 150])
    #expect(abs(try #require(share(floored, with: "c")) - 350.0 / 500) < 1e-9)
    // A side edge is the tile's: it sets the tile's width.
    #expect(resize(tile, "b", frames: frames, to: CGRect(x: 0, y: 210, width: 620, height: 300)) == [.tileWidth(620)])
}

@Test func aGridResizeTradesAcrossTheSplitOfTheDraggedEdge() throws {
    let tile = Tile(panes: .v(.h(.p("a"), .p("b")), .h(.p("c"), .p("d"))), widthFraction: 1)
    let frames: [String: CGRect] = [
        "a": CGRect(x: 0, y: 0, width: 400, height: 300), "b": CGRect(x: 410, y: 0, width: 400, height: 300),
        "c": CGRect(x: 0, y: 310, width: 400, height: 300), "d": CGRect(x: 410, y: 310, width: 400, height: 300)
    ]
    // a's right edge is shared with b: only the top row's split changes.
    let right = resize(tile, "a", frames: frames, to: CGRect(x: 0, y: 0, width: 500, height: 300))
    #expect(right.count == 1)
    #expect(abs(try #require(share(right, with: "b")) - 500.0 / 800) < 1e-9)
    // a's bottom edge is shared with the row below: the rows trade.
    let corner = resize(tile, "a", frames: frames, to: CGRect(x: 0, y: 0, width: 500, height: 350))
    #expect(corner.count == 2)
    #expect(abs(try #require(share(corner, with: "c")) - 350.0 / 600) < 1e-9)
    // b's right edge is the tile's: it sets the width; its top edge changes nothing.
    #expect(resize(tile, "b", frames: frames, to: CGRect(x: 410, y: 0, width: 500, height: 300))
        == [.tileWidth(910)])
    #expect(resize(tile, "b", frames: frames, to: CGRect(x: 410, y: -40, width: 400, height: 340)).isEmpty)
    // A pane whose neighbor's frame is unknown changes nothing on that axis.
    var unknown = frames
    unknown["b"] = nil
    #expect(resize(tile, "a", frames: unknown, to: CGRect(x: 0, y: 0, width: 500, height: 300)).isEmpty)
}

// MARK: - Relaunch places

private let start = Date(timeIntervalSince1970: 1_000)

@Test func aRelaunchedStackMemberReturnsIntoItsStack() {
    let gone = record("old", app: "updated", pid: 2)
    var windows = [record("left", app: "left", pid: 1), record("top", app: "top", pid: 3), gone,
                   record("bottom", app: "bottom", pid: 4)]
    var state = WorkspaceState.stacked([["left"], ["top", "old", "bottom"]], focus: "old", widths: [0.5, 0.6],
                      weights: [[1], [1, 2, 1]])
    var restoration = WorkspaceRestoration()
    var places = RelaunchPlaces()
    quit([gone], pid: 2, windows: &windows, state: &state, restoration: &restoration, places: &places, at: start)
    #expect(state.currentTileWindowIDs == [["left"], ["top", "bottom"]])
    state.focus(windowID: "left")

    let placements = places.place(windows + [record("new", app: "updated", pid: 20)], state: &state,
                                  restoration: &restoration, at: start.addingTimeInterval(5))

    #expect(placements.map(\.windowID) == ["new"])
    #expect(state.currentTileWindowIDs == [["left"], ["top", "new", "bottom"]])
    #expect(state.currentSpace.tiles[1].panes.weight(of: "new") == 2)
    #expect(state.currentSpace.tileWidthFraction(containing: "new") == 0.6)
    #expect(state.focusedWindowID == "left")
}

/// The insertion index was a window index; next to a stack it is a tile index.
@Test func aRelaunchedLoneWindowReturnsBesideAStackAtItsTile() {
    let gone = record("old", app: "updated", pid: 2)
    var windows = [record("a", app: "a", pid: 1), record("b", app: "b", pid: 3), gone, record("c", app: "c", pid: 4)]
    var state = WorkspaceState.stacked([["a", "b"], ["old"], ["c"]], focus: "c")
    var restoration = WorkspaceRestoration()
    var places = RelaunchPlaces()
    quit([gone], pid: 2, windows: &windows, state: &state, restoration: &restoration, places: &places, at: start)

    _ = places.place(windows + [record("new", app: "updated", pid: 20)], state: &state,
                     restoration: &restoration, at: start.addingTimeInterval(5))

    #expect(state.currentTileWindowIDs == [["a", "b"], ["new"], ["c"]])
}

@Test func aRelaunchedAppWhoseWindowsWereAStackRebuildsIt() {
    let first = record("o1", app: "updated", pid: 2)
    let second = record("o2", app: "updated", pid: 2)
    var windows = [record("x", app: "x", pid: 1), first, second]
    var state = WorkspaceState.stacked([["x"], ["o1", "o2"]], focus: "x", widths: [0.5, 0.7])
    var restoration = WorkspaceRestoration()
    var places = RelaunchPlaces()
    quit([first, second], pid: 2, windows: &windows, state: &state, restoration: &restoration, places: &places, at: start)
    #expect(state.currentTileWindowIDs == [["x"]])

    _ = places.place(windows + [record("n1", app: "updated", pid: 20), record("n2", app: "updated", pid: 20)],
                     state: &state, restoration: &restoration, at: start.addingTimeInterval(5))

    #expect(state.currentTileWindowIDs == [["x"], ["n1", "n2"]])
    #expect(state.currentSpace.tileWidthFraction(containing: "n2") == 0.7)
}

@Test func aRelaunchedGridMemberReturnsToItsPane() {
    let gone = record("old", app: "updated", pid: 2)
    var windows = [record("x", app: "x", pid: 1), record("a", app: "a", pid: 3), gone,
                   record("c", app: "c", pid: 4), record("d", app: "d", pid: 5)]
    let grid = PaneTree.v(.h(.p("a"), .p("old"), weights: [2, 1]), .h(.p("c"), .p("d")))
    var state = WorkspaceState(spaces: [SpaceState(tiles: [
        Tile(windowID: "x", widthFraction: 0.3), Tile(panes: grid, widthFraction: 0.9)
    ], focusedWindowID: "x")])
    var restoration = WorkspaceRestoration()
    var places = RelaunchPlaces()
    quit([gone], pid: 2, windows: &windows, state: &state, restoration: &restoration, places: &places, at: start)

    _ = places.place(windows + [record("new", app: "updated", pid: 20)], state: &state,
                     restoration: &restoration, at: start.addingTimeInterval(5))

    #expect(state.currentSpace.tiles[1].panes == grid.mapWindowIDs { $0 == "old" ? "new" : $0 })
    #expect(state.currentSpace.tileWidthFraction(containing: "new") == 0.9)
    #expect(state.focusedWindowID == "x")
}

@Test func aRelaunchedAppWhoseWindowsWereSideBySideRebuildsTheTileAtItsWidth() {
    let first = record("o1", app: "updated", pid: 2)
    let second = record("o2", app: "updated", pid: 2)
    var windows = [record("x", app: "x", pid: 1), first, second]
    var state = WorkspaceState(spaces: [SpaceState(tiles: [
        Tile(windowID: "x", widthFraction: 0.3), Tile(panes: .h(.p("o1"), .p("o2")), widthFraction: 0.9)
    ], focusedWindowID: "x")])
    var restoration = WorkspaceRestoration()
    var places = RelaunchPlaces()
    quit([first, second], pid: 2, windows: &windows, state: &state, restoration: &restoration, places: &places, at: start)

    _ = places.place(windows + [record("n1", app: "updated", pid: 20), record("n2", app: "updated", pid: 20)],
                     state: &state, restoration: &restoration, at: start.addingTimeInterval(5))

    #expect(state.currentSpace.tiles[1].panes == .h(.p("n1"), .p("n2")))
    #expect(abs(state.currentSpace.tileWidthFraction(containing: "n1") - 0.9) < 1e-9)
}

// MARK: - Restoration and rollback

@Test func aRollbackReturnsToTheTilesFromBeforeTheTransition() {
    let stacked = WorkspaceState.stacked([["a"], ["b", "c"]], focus: "c", weights: [[1], [2, 1]])
    var restoration = WorkspaceRestoration()
    var state = stacked
    restoration.beginTransition(from: state)
    state.expel(windowID: "c", toward: 1, inSpace: 0)
    #expect(state.currentTileWindowIDs == [["a"], ["b"], ["c"]])

    #expect(restoration.rollBack(state: &state, windowIDs: ["a", "b", "c"], trackedWindowIDs: ["a", "b", "c"]))

    #expect(state == stacked)
}

@Test func aStackedWindowThatWasUnavailableRejoinsItsStack() {
    var restoration = WorkspaceRestoration()
    var state = WorkspaceState.stacked([["a"], ["b", "c", "d"]], focus: "a", weights: [[1], [1, 3, 1]])
    // c is still tracked but not live, as a busy or hidden app's window.
    restoration.reconcile(state: &state, windowIDs: ["a", "b", "d"], trackedWindowIDs: ["a", "b", "c", "d"])
    #expect(state.currentTileWindowIDs == [["a"], ["b", "d"]])

    restoration.reconcile(state: &state, windowIDs: ["a", "b", "c", "d"], trackedWindowIDs: ["a", "b", "c", "d"])

    #expect(state.currentTileWindowIDs == [["a"], ["b", "c", "d"]])
    #expect(state.currentSpace.tiles[1].panes.weight(of: "c") == 3)
}

@Test func pausingKeepsStacksInTheRememberedLayout() {
    var restoration = WorkspaceRestoration()
    let stacked = WorkspaceState.stacked([["a"], ["b", "c"]], focus: "b")
    let paused = restoration.pause(state: stacked, windowIDs: ["a", "b", "c"], trackedWindowIDs: ["a", "b", "c"])
    #expect(paused.currentTileWindowIDs == [["a"], ["b", "c"]])
    #expect(paused.isPaused)
}

@Test func aRollbackAndAPauseKeepAGrid() {
    let grid = WorkspaceState(spaces: [SpaceState(tiles: [
        Tile(windowID: "x", widthFraction: 0.3),
        Tile(panes: .v(.h(.p("a"), .p("b"), weights: [1, 2]), .h(.p("c"), .p("d"))), widthFraction: 0.8)
    ], focusedWindowID: "b")])
    let ids = ["x", "a", "b", "c", "d"]
    var restoration = WorkspaceRestoration()
    var state = grid
    restoration.beginTransition(from: state)
    state.expel(windowID: "b", toward: 1, inSpace: 0)
    #expect(restoration.rollBack(state: &state, windowIDs: ids, trackedWindowIDs: Set(ids)))
    #expect(state == grid)

    let paused = restoration.pause(state: grid, windowIDs: ids, trackedWindowIDs: Set(ids))
    #expect(paused.currentSpace.tiles == grid.currentSpace.tiles)
}

@Test func aGridWindowThatWasUnavailableReturnsToItsPane() {
    var restoration = WorkspaceRestoration()
    let grid = WorkspaceState(spaces: [SpaceState(tiles: [
        Tile(panes: .v(.h(.p("a"), .p("b")), .h(.p("c"), .p("d")), weights: [2, 1]), widthFraction: 0.8)
    ], focusedWindowID: "a")])
    var state = grid
    restoration.reconcile(state: &state, windowIDs: ["a", "b", "d"], trackedWindowIDs: ["a", "b", "c", "d"])
    #expect(state.currentSpace.tiles[0].panes == .v(.h(.p("a"), .p("b")), .p("d"), weights: [2, 1]))

    restoration.reconcile(state: &state, windowIDs: ["a", "b", "c", "d"], trackedWindowIDs: ["a", "b", "c", "d"])

    #expect(state.currentSpace.tiles == grid.currentSpace.tiles)
}
