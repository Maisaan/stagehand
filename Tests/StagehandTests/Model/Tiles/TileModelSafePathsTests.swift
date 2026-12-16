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

// MARK: - The model, against in-memory windows

@MainActor
@Suite(.serialized)
struct TileScenarioTests {
    private static let grid = PaneTree.v(.h(.p("a"), .p("b")), .h(.p("c"), .p("d")))

    private func paneGap(_ harness: ModelHarness) -> CGFloat {
        CGFloat(max(0, harness.model.gap))
    }

    private func screenWidth() -> CGFloat {
        NSScreen.screens.first?.visibleFrame.width ?? 1_440
    }

    /// The user moved or resized the focused window and released it.
    private func userChanged(_ harness: ModelHarness, _ id: String, to frame: CGRect) async {
        harness.model.lastTransition = .distantPast
        harness.windows.userSetFrame(id, frame)
        harness.model.refreshWindows()
        await harness.settle()
    }

    @Test func aStackFillsTheHeightAndRefreshesKeepIt() async throws {
        let harness = await ModelHarness.laidOut([["a"], ["b", "c"]], focus: "b")
        defer { harness.cleanUp() }
        let available = try #require(harness.model.availableFrame)
        let gap = CGFloat(max(0, harness.model.gap))
        let b = harness.frame(of: "b")
        let c = harness.frame(of: "c")
        #expect(b.minX == c.minX)
        #expect(abs(b.minY - available.minY) <= 1 && abs(c.maxY - available.maxY) <= 1)
        #expect(abs(c.minY - b.maxY - gap) <= 1)
        #expect(abs(b.height - c.height) <= 1)

        harness.model.refreshWindows(forceLayout: true)
        await harness.settle()

        #expect(harness.model.state.currentTileWindowIDs == [["a"], ["b", "c"]])
        #expect(harness.frame(of: "c") == c)
        #expect(harness.ranWithoutPausing)
    }

    @Test func focusWithinATileDoesNotSlideTheRibbon() async {
        let harness = await ModelHarness.laidOut([["a"], ["b", "c"]], focus: "b")
        defer { harness.cleanUp() }

        harness.model.focusWindow("c")
        await harness.settle()

        #expect(harness.model.state.focusedWindowID == "c")
        #expect(harness.windows.focusedWindowID() == "c")
        #expect(harness.details(of: "navigation_motion_planned").last?["slideEnabled"] == "false")
        #expect(harness.model.state.currentTileWindowIDs == [["a"], ["b", "c"]])
        #expect(harness.ranWithoutPausing)
    }

    @Test func aMemberDroppedWithinItsTileMovesUpOrDown() async {
        let harness = await ModelHarness.laidOut([["a"], ["b", "c"]], focus: "c")
        defer { harness.cleanUp() }
        let b = harness.frame(of: "b")

        await userChanged(harness, "c", to: harness.frame(of: "c").offsetBy(dx: 30, dy: b.minY - 20 - harness.frame(of: "c").minY))

        #expect(harness.model.state.currentTileWindowIDs == [["a"], ["c", "b"]])
        #expect(harness.model.state.focusedWindowID == "c")
        #expect(abs(harness.frame(of: "c").minY - b.minY) <= 1)
        #expect(harness.ranWithoutPausing)
    }

    @Test func aMemberDroppedOutsideItsTileBecomesItsOwnTileThere() async throws {
        let harness = await ModelHarness.laidOut([["a"], ["b", "c"]], focus: "c")
        defer { harness.cleanUp() }
        let available = try #require(harness.model.availableFrame)
        let c = harness.frame(of: "c")

        await userChanged(harness, "c", to: CGRect(x: available.maxX - c.width / 2, y: c.minY,
                                                    width: c.width, height: c.height))

        #expect(harness.model.state.currentTileWindowIDs == [["a"], ["b"], ["c"]])
        #expect(harness.model.state.focusedWindowID == "c")
        #expect(abs(harness.model.state.currentSpace.tileWidthFraction(containing: "c") - 0.25) < 0.001)
        #expect(harness.ranWithoutPausing)
    }

    /// A lone window's drop counted windows; beside a stack it counts tiles.
    @Test func aLoneWindowDroppedPastAStackLandsAfterIt() async {
        let harness = await ModelHarness.laidOut([["a"], ["b", "c"], ["d"]], focus: "a")
        defer { harness.cleanUp() }
        let stackFrame = harness.frame(of: "b")
        let d = harness.frame(of: "d")
        let a = harness.frame(of: "a")
        // Between the stack's center and d's center.
        let midX = (stackFrame.midX + d.midX) / 2

        await userChanged(harness, "a", to: CGRect(x: midX - a.width / 2, y: a.minY, width: a.width, height: a.height))

        #expect(harness.model.state.currentTileWindowIDs == [["b", "c"], ["a"], ["d"]])
        #expect(harness.ranWithoutPausing)
    }

    @Test func resizingAStackedWindowTradesHeightWithItsNeighborAndSetsTheTileWidth() async throws {
        let harness = await ModelHarness.laidOut([["a"], ["b", "c"]], focus: "b")
        defer { harness.cleanUp() }
        let available = try #require(harness.model.availableFrame)
        let preferred = harness.model.preferredHeights["b"]
        let b = harness.frame(of: "b")
        let c = harness.frame(of: "c")

        // b's bottom edge down 80: c gives the height.
        await userChanged(harness, "b", to: CGRect(x: b.minX, y: b.minY, width: b.width, height: b.height + 80))
        #expect(abs(harness.frame(of: "b").height - (b.height + 80)) <= 1)
        #expect(abs(harness.frame(of: "c").height - (c.height - 80)) <= 1)
        #expect(abs(harness.frame(of: "b").minY - b.minY) <= 1)
        #expect(harness.model.preferredHeights["b"] == preferred)

        // c's top edge up 40: b, above it, gives the height.
        harness.model.focusWindow("c")
        await harness.settle()
        let c2 = harness.frame(of: "c")
        await userChanged(harness, "c", to: CGRect(x: c2.minX, y: c2.minY - 40, width: c2.width, height: c2.height + 40))
        #expect(abs(harness.frame(of: "c").height - (c2.height + 40)) <= 1)
        #expect(abs(harness.frame(of: "b").height - (b.height + 40)) <= 1)

        // A wider c widens the tile, both members with it.
        let c3 = harness.frame(of: "c")
        await userChanged(harness, "c", to: CGRect(x: c3.minX, y: c3.minY, width: c3.width + 120, height: c3.height))
        #expect(abs(harness.frame(of: "c").width - (c3.width + 120)) <= 1)
        #expect(abs(harness.frame(of: "b").width - (c3.width + 120)) <= 1)
        #expect(abs(harness.model.state.currentSpace.tileWidthFraction(containing: "b") - Double((c3.width + 120) / available.width)) < 0.001)
        #expect(harness.model.state.currentTileWindowIDs == [["a"], ["b", "c"]])
        #expect(harness.ranWithoutPausing)
    }

    @Test func theHeightShortcutsLeaveAStackedWindowsPreferenceAlone() async {
        let harness = await ModelHarness.laidOut([["a"], ["b", "c"]], focus: "b")
        defer { harness.cleanUp() }
        let preferred = harness.model.preferredHeights["b"]
        let b = harness.frame(of: "b")

        harness.model.navigate(.shrinkHeight)
        await harness.settle()

        #expect(harness.model.preferredHeights["b"] == preferred)
        #expect(harness.frame(of: "b") == b)
    }

    /// Each refused width was written back to the tile, so two members with
    /// different minimum widths overwrote each other's in one pass.
    @Test func stackMembersRefusingTheWidthNeverOverwriteEachOther() async throws {
        let width = NSScreen.screens.first?.visibleFrame.width ?? 1_440
        let harness = await ModelHarness.laidOut([["a"], ["b", "c"]], focus: "b") { windows in
            windows.minimumSizes = [
                "a": CGSize(width: width * 0.3, height: 1),
                "b": CGSize(width: width * 0.5, height: 1),
                "c": CGSize(width: width * 0.4, height: 1)
            ]
        }
        defer { harness.cleanUp() }
        let available = try #require(harness.model.availableFrame)
        #expect(Set(harness.windows.clampedFrameWrites).isSuperset(of: ["a", "b", "c"]))

        let space = harness.model.state.currentSpace
        #expect(abs(space.tileWidthFraction(containing: "b") - 0.5) < 0.001)
        #expect(abs(space.tileWidthFraction(containing: "a") - 0.3) < 0.001)
        #expect(abs(harness.frame(of: "b").width - available.width * 0.5) <= 1)
        #expect(abs(harness.frame(of: "c").width - available.width * 0.4) <= 1)
        // The narrower window is centered in the tile's width.
        #expect(abs(harness.frame(of: "b").midX - harness.frame(of: "c").midX) <= 1)
        #expect(harness.ranWithoutPausing)
    }

    @Test func aStackThatFitsSnapsIntoPlaceAndPaneFocusFollows() async throws {
        let harness = await ModelHarness.laidOut([["a"], ["b"]], focus: "a")
        defer { harness.cleanUp() }
        let available = try #require(harness.model.availableFrame)

        harness.model.changeTiles(.arrange(.stacked))
        await harness.settle()

        #expect(harness.model.state.currentTileWindowIDs == [["a", "b"]])
        #expect(harness.model.state.focusedWindowID == "a")
        #expect(harness.details(of: "navigation_motion_planned").last?["slideEnabled"] == "false")
        #expect(harness.frame(of: "b").minY > harness.frame(of: "a").maxY)
        #expect(abs(harness.frame(of: "b").maxY - available.maxY) <= 1)

        harness.model.changeTiles(.focusPane(.down))
        await harness.settle()
        #expect(harness.model.state.focusedWindowID == "b")
        #expect(harness.windows.focusedWindowID() == "b")
        #expect(harness.details(of: "navigation_motion_planned").last?["slideEnabled"] == "false")
        #expect(harness.events("tile_change_refused").isEmpty)
        #expect(harness.ranWithoutPausing)
    }

    @Test func aStackKnownNotToFitIsRefusedBeforeItIsMadeWithoutPausing() async throws {
        let harness = await ModelHarness.laidOut([["a"], ["b"]], focus: "a")
        defer { harness.cleanUp() }
        let available = try #require(harness.model.availableFrame)
        var refusals: [TileRefusal] = []
        harness.model.onTileChangeRefused = { refusals.append($0) }
        harness.model.learnedMinimumHeights = ["a": available.height * 0.6, "b": available.height * 0.6]
        let before = harness.model.state
        let writes = harness.windows.setFrameCalls.count

        harness.model.changeTiles(.arrange(.stacked))
        await harness.settle()

        #expect(harness.model.state == before)
        #expect(harness.windows.setFrameCalls.count == writes)
        #expect(refusals.count == 1)
        let event = try #require(harness.details(of: "tile_change_refused").last)
        #expect(event["decided"] == "before_change")
        #expect(event["reason"] == "tile_does_not_fit")
        #expect(harness.details(of: "change_queued").last?["operation"] == "tiles.arrange.stacked")
        #expect(harness.ranWithoutPausing)
        #expect(harness.model.warning == nil)
    }

    @Test func aStackFoundNotToFitByItsLayoutIsUndoneWithoutPausingAndRefusedNextTime() async throws {
        let harness = await ModelHarness.laidOut([["a"], ["b"]], focus: "a")
        defer { harness.cleanUp() }
        let available = try #require(harness.model.availableFrame)
        var refusals: [TileRefusal] = []
        harness.model.onTileChangeRefused = { refusals.append($0) }
        harness.windows.minimumSizes = [
            "a": CGSize(width: 1, height: available.height * 0.6),
            "b": CGSize(width: 1, height: available.height * 0.6)
        ]
        let a = harness.frame(of: "a")

        harness.model.changeTiles(.arrange(.stacked))
        await harness.settle()

        #expect(harness.model.state.currentTileWindowIDs == [["a"], ["b"]])
        #expect(harness.model.state.focusedWindowID == "a")
        #expect(harness.details(of: "tile_change_refused").map { $0["decided"] } == ["after_layout"])
        #expect(refusals.count == 1)
        #expect(harness.frame(of: "a").minX == a.minX)
        #expect(harness.model.learnedMinimumHeights.keys.sorted() == ["a", "b"])
        #expect(harness.ranWithoutPausing)

        harness.model.changeTiles(.arrange(.stacked))
        await harness.settle()

        #expect(harness.model.state.currentTileWindowIDs == [["a"], ["b"]])
        #expect(harness.details(of: "tile_change_refused").map { $0["decided"] }
            == ["after_layout", "before_change"])
        #expect(refusals.count == 2)
        #expect(harness.ranWithoutPausing)
    }

    /// observedHeights lived only inside one layout, so every layout asked for the
    /// refused height again and needed a second pass to correct it.
    @Test func aLearnedMinimumHeightSizesTheNextLayoutAtOnce() async throws {
        // More than half the screen, so an equal share is refused, but less than the
        // preferred height a lone window takes in the harness.
        let tall = ((NSScreen.screens.first?.visibleFrame.height ?? 900) * 0.7).rounded()
        let harness = await ModelHarness.laidOut([["a"], ["b", "c"]], focus: "b") { windows in
            windows.minimumSizes = ["c": CGSize(width: 1, height: tall)]
        }
        defer { harness.cleanUp() }
        #expect(harness.model.learnedMinimumHeights["c"] == tall)
        #expect(abs(harness.frame(of: "c").height - tall) <= 1)
        let refused = harness.windows.clampedFrameWrites.count
        let writes = harness.windows.setFrameCalls.count

        harness.model.refreshWindows(forceLayout: true)
        await harness.settle()

        #expect(harness.windows.clampedFrameWrites.count == refused)
        #expect(harness.windows.setFrameCalls.count == writes)
        #expect(harness.ranWithoutPausing)
    }

    @Test func aGridBuiltInStateLaysOutFlush() async throws {
        let harness = await ModelHarness.laidOut([Tile(panes: Self.grid, widthFraction: 1)], focus: "a")
        defer { harness.cleanUp() }
        let available = try #require(harness.model.availableFrame)
        let gap = paneGap(harness)
        let (a, b, c, d) = (harness.frame(of: "a"), harness.frame(of: "b"), harness.frame(of: "c"), harness.frame(of: "d"))
        #expect(abs(a.minX - available.minX) <= 1 && abs(b.maxX - available.maxX) <= 1)
        #expect(abs(a.minY - available.minY) <= 1 && abs(c.maxY - available.maxY) <= 1)
        // Rows share their top and bottom edges, columns their left and right edges.
        #expect(a.minY == b.minY && a.maxY == b.maxY && c.minY == d.minY && c.maxY == d.maxY)
        #expect(a.minX == c.minX && a.maxX == c.maxX && b.minX == d.minX && b.maxX == d.maxX)
        #expect(abs(b.minX - a.maxX - gap) <= 1 && abs(c.minY - a.maxY - gap) <= 1)
        #expect(harness.windows.clampedFrameWrites.isEmpty)
        #expect(harness.ranWithoutPausing)
    }

    /// Minimum widths lived only inside one layout, so every layout of a
    /// side-by-side tile asked for the refused width again and corrected it.
    @Test func aLearnedMinimumWidthSizesTheNextLayoutAtOnce() async throws {
        let wide = (screenWidth() * 0.6).rounded()
        let harness = await ModelHarness.laidOut([Tile(panes: .h(.p("a"), .p("b")), widthFraction: 1)], focus: "a") { windows in
            windows.minimumSizes = ["a": CGSize(width: wide, height: 1)]
        }
        defer { harness.cleanUp() }
        let available = try #require(harness.model.availableFrame)
        #expect(harness.model.learnedMinimumWidths["a"] == wide)
        #expect(abs(harness.frame(of: "a").width - wide) <= 1)
        #expect(abs(harness.frame(of: "b").minX - harness.frame(of: "a").maxX - paneGap(harness)) <= 1)
        #expect(abs(harness.frame(of: "b").maxX - available.maxX) <= 1)
        let refused = harness.windows.clampedFrameWrites.count
        let writes = harness.windows.setFrameCalls.count

        harness.model.refreshWindows(forceLayout: true)
        await harness.settle()

        #expect(harness.windows.clampedFrameWrites.count == refused)
        #expect(harness.windows.setFrameCalls.count == writes)
        #expect(harness.ranWithoutPausing)
    }

    @Test func aSideBySideTileWidensToItsPanesLearnedMinimums() async throws {
        let width = screenWidth()
        let harness = await ModelHarness.laidOut([Tile(windowID: "x", widthFraction: 0.25),
                                     Tile(panes: .h(.p("a"), .p("b")), widthFraction: 0.5)], focus: "a") { windows in
            windows.minimumSizes = ["a": CGSize(width: width * 0.4, height: 1),
                                    "b": CGSize(width: width * 0.3, height: 1)]
        }
        defer { harness.cleanUp() }
        let available = try #require(harness.model.availableFrame)
        let required = (width * 0.7 + paneGap(harness)) / available.width
        #expect(abs(harness.model.state.currentSpace.tileWidthFraction(containing: "a") - Double(required)) < 0.001)
        #expect(abs(harness.frame(of: "a").width - width * 0.4) <= 1)
        #expect(abs(harness.frame(of: "b").width - width * 0.3) <= 1)
        #expect(harness.frame(of: "b").minX > harness.frame(of: "a").maxX)
        #expect(abs(harness.model.state.currentSpace.tileWidthFraction(containing: "x") - 0.25) < 0.001)
        #expect(harness.ranWithoutPausing)
    }

    @Test func aTileKnownTooWideIsRefusedBeforeItIsMadeWithoutPausing() async throws {
        let harness = await ModelHarness.laidOut([["a"], ["b"]], focus: "a")
        defer { harness.cleanUp() }
        let available = try #require(harness.model.availableFrame)
        var refusals: [TileRefusal] = []
        harness.model.onTileChangeRefused = { refusals.append($0) }
        harness.model.learnedMinimumWidths = ["a": available.width * 0.6, "b": available.width * 0.6]
        let before = harness.model.state
        let writes = harness.windows.setFrameCalls.count

        harness.model.changeTiles(.arrange(.sideBySide))
        await harness.settle()

        #expect(harness.model.state == before)
        #expect(harness.windows.setFrameCalls.count == writes)
        #expect(refusals.count == 1)
        let event = try #require(harness.details(of: "tile_change_refused").last)
        #expect(event["decided"] == "before_change")
        #expect(event["reason"] == "tile_does_not_fit")
        #expect(event["operation"] == "tiles.arrange.sideBySide")
        #expect(Double(event["requiredWidth"] ?? "") ?? 0 > Double(available.width))
        #expect(harness.ranWithoutPausing)
        #expect(harness.model.warning == nil)
    }

    @Test func aTileFoundTooWideByItsLayoutIsUndoneWithoutPausingAndRefusedNextTime() async throws {
        let harness = await ModelHarness.laidOut([["a"], ["b"]], focus: "a")
        defer { harness.cleanUp() }
        let available = try #require(harness.model.availableFrame)
        var refusals: [TileRefusal] = []
        harness.model.onTileChangeRefused = { refusals.append($0) }
        harness.windows.minimumSizes = [
            "a": CGSize(width: available.width * 0.6, height: 1),
            "b": CGSize(width: available.width * 0.6, height: 1)
        ]

        harness.model.changeTiles(.arrange(.sideBySide))
        await harness.settle()

        #expect(harness.model.state.currentTileWindowIDs == [["a"], ["b"]])
        #expect(harness.model.state.focusedWindowID == "a")
        #expect(harness.details(of: "tile_change_refused").map { $0["decided"] } == ["after_layout"])
        #expect(refusals.count == 1)
        #expect(harness.model.learnedMinimumWidths.keys.sorted() == ["a", "b"])
        #expect(harness.ranWithoutPausing)

        harness.model.changeTiles(.arrange(.sideBySide))
        await harness.settle()

        #expect(harness.model.state.currentTileWindowIDs == [["a"], ["b"]])
        #expect(harness.details(of: "tile_change_refused").map { $0["decided"] }
            == ["after_layout", "before_change"])
        #expect(refusals.count == 2)
        #expect(harness.ranWithoutPausing)
    }

    /// Leaving a tile only shrinks what it needs, so it is never refused, even
    /// when the tile left behind is still too tall.
    @Test func leavingATileThatDoesNotFitIsNotRefused() async throws {
        let harness = await ModelHarness.laidOut([["a", "b", "c"]], focus: "a")
        defer { harness.cleanUp() }
        let available = try #require(harness.model.availableFrame)
        harness.model.learnedMinimumHeights = ["b": available.height * 0.6, "c": available.height * 0.6]

        harness.model.changeTiles(.moveWindowSideways(direction: 1))
        await harness.settle()

        #expect(harness.model.state.currentTileWindowIDs == [["b", "c"], ["a"]])
        #expect(harness.events("tile_change_refused").isEmpty)
        #expect(harness.ranWithoutPausing)
    }

    @Test func aLayoutNeedingMoreWindowsThanTheSpaceHasIsRefused() async throws {
        let harness = await ModelHarness.laidOut([["a"], ["b"]], focus: "a")
        defer { harness.cleanUp() }
        let before = harness.model.state
        let writes = harness.windows.setFrameCalls.count

        harness.model.changeTiles(.arrange(.grid))
        await harness.settle()

        #expect(harness.model.state == before)
        #expect(harness.windows.setFrameCalls.count == writes)
        let event = try #require(harness.details(of: "tile_change_refused").last)
        #expect(event["reason"] == "not_enough_windows")
        #expect(event["neededWindows"] == "4" && event["availableWindows"] == "2")
        #expect(harness.overlays.notices == ["Not arranged: this space needs 4 windows for that layout."])
        #expect(harness.ranWithoutPausing)
    }

    @Test func aWindowDroppedOnAnotherPaneOfItsGridSwapsWithIt() async {
        let harness = await ModelHarness.laidOut([Tile(panes: Self.grid, widthFraction: 1)], focus: "a")
        defer { harness.cleanUp() }
        let a = harness.frame(of: "a")
        let d = harness.frame(of: "d")

        await userChanged(harness, "a", to: a.offsetBy(dx: d.midX - a.midX - 20, dy: d.midY - a.midY + 15))

        #expect(harness.model.state.currentSpace.tiles[0].panes == .v(.h(.p("d"), .p("b")), .h(.p("c"), .p("a"))))
        #expect(harness.model.state.focusedWindowID == "a")
        #expect(harness.frame(of: "a") == d)
        #expect(harness.frame(of: "d") == a)
        #expect(harness.ranWithoutPausing)
    }

    @Test func resizingAGridPaneTradesAtSharedEdgesAndSetsTheWidthAtTheTilesSide() async throws {
        let harness = await ModelHarness.laidOut([Tile(panes: Self.grid, widthFraction: 0.75)], focus: "a")
        defer { harness.cleanUp() }
        let available = try #require(harness.model.availableFrame)
        let (a, b, c, d) = (harness.frame(of: "a"), harness.frame(of: "b"), harness.frame(of: "c"), harness.frame(of: "d"))

        // a's right edge, shared with b, moves 80 right: only the top row changes.
        await userChanged(harness, "a", to: CGRect(x: a.minX, y: a.minY, width: a.width + 80, height: a.height))
        #expect(abs(harness.frame(of: "a").width - (a.width + 80)) <= 1)
        #expect(abs(harness.frame(of: "b").width - (b.width - 80)) <= 1)
        #expect(abs(harness.frame(of: "b").maxX - b.maxX) <= 1)
        #expect(harness.frame(of: "c") == c && harness.frame(of: "d") == d)

        // a's bottom edge, shared with the row below, moves 40 down: the rows trade.
        let a2 = harness.frame(of: "a")
        await userChanged(harness, "a", to: CGRect(x: a2.minX, y: a2.minY, width: a2.width, height: a2.height + 40))
        #expect(abs(harness.frame(of: "a").height - (a.height + 40)) <= 1)
        #expect(abs(harness.frame(of: "b").height - (b.height + 40)) <= 1)
        #expect(abs(harness.frame(of: "c").height - (c.height - 40)) <= 1)

        // a's top edge is the tile's: the next layout restores the full height.
        let a3 = harness.frame(of: "a")
        await userChanged(harness, "a", to: CGRect(x: a3.minX, y: a3.minY + 30, width: a3.width, height: a3.height - 30))
        #expect(harness.frame(of: "a") == a3)

        // b's right edge is the tile's: it sets the tile's width.
        harness.model.focusWindow("b")
        await harness.settle()
        let b2 = harness.frame(of: "b")
        let tileWidth = b2.maxX - a3.minX
        await userChanged(harness, "b", to: CGRect(x: b2.minX, y: b2.minY, width: b2.width + 100, height: b2.height))
        #expect(abs(harness.model.state.currentSpace.tileWidthFraction(containing: "b")
            - Double((tileWidth + 100) / available.width)) < 0.001)
        #expect(harness.model.state.currentSpace.tiles[0].panes.windowIDs == ["a", "b", "c", "d"])
        #expect(harness.ranWithoutPausing)
    }

    @Test func focusWithinAGridDoesNotSlideTheRibbon() async {
        let harness = await ModelHarness.laidOut([Tile(windowID: "x", widthFraction: 0.25),
                                     Tile(panes: Self.grid, widthFraction: 0.7)], focus: "a")
        defer { harness.cleanUp() }
        let a = harness.frame(of: "a")

        harness.model.focusWindow("d")
        await harness.settle()

        #expect(harness.model.state.focusedWindowID == "d")
        #expect(harness.details(of: "navigation_motion_planned").last?["slideEnabled"] == "false")
        #expect(harness.frame(of: "a") == a)
        #expect(harness.ranWithoutPausing)
    }

    @Test func aFailedSwitchAndAPauseKeepAGrid() async {
        let harness = await ModelHarness.laidOut([Tile(windowID: "x", widthFraction: 0.25),
                                     Tile(panes: Self.grid, widthFraction: 0.7)], focus: "d")
        defer { harness.cleanUp() }
        let tiles = harness.model.state.currentSpace.tiles
        harness.windows.refusesFocus = ["x"]

        harness.model.focusWindow("x")
        await harness.settle()

        #expect(harness.events("automatic_pause").count == 1)
        #expect(harness.model.state.currentSpace.tiles == tiles)
        #expect(harness.model.state.focusedWindowID == "d")

        harness.windows.refusesFocus = []
        harness.model.start()
        await harness.settle()
        #expect(harness.model.state.currentSpace.tiles == tiles)
    }

    @Test func aFailedSwitchRollsBackToTheStackedTiles() async {
        let harness = await ModelHarness.laidOut([["a"], ["b", "c"]], focus: "c")
        defer { harness.cleanUp() }
        harness.windows.refusesFocus = ["a"]

        harness.model.focusWindow("a")
        await harness.settle()

        #expect(harness.events("automatic_pause").count == 1)
        #expect(harness.model.state.currentTileWindowIDs == [["a"], ["b", "c"]])
        #expect(harness.model.state.focusedWindowID == "c")
    }

    @Test func pausingAndResumingKeepsStacks() async {
        let harness = await ModelHarness.laidOut([["a"], ["b", "c"]], focus: "c")
        defer { harness.cleanUp() }
        let c = harness.frame(of: "c")

        harness.model.pause()
        harness.model.start()
        await harness.settle()

        #expect(harness.model.state.currentTileWindowIDs == [["a"], ["b", "c"]])
        #expect(harness.model.state.focusedWindowID == "c")
        #expect(harness.frame(of: "c") == c)
        #expect(harness.ranWithoutPausing)
    }
}
