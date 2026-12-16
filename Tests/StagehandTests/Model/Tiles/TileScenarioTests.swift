import AppKit
@testable import StagehandCore
import Testing
@testable import Stagehand
@testable import StagehandPlatform
import StagehandTestSupport

// MARK: - The model, against in-memory windows

@MainActor
@Suite(.serialized)
struct TileScenarioTests {
    static let grid = PaneTree.v(.h(.p("a"), .p("b")), .h(.p("c"), .p("d")))

    func paneGap(_ harness: ModelHarness) -> CGFloat {
        CGFloat(max(0, harness.model.gap))
    }

    func screenWidth() -> CGFloat {
        NSScreen.screens.first?.visibleFrame.width ?? 1_440
    }

    /// The user moved or resized the focused window and released it.
    func userChanged(_ harness: ModelHarness, _ id: String, to frame: CGRect) async {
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
