import AppKit
@testable import StagehandCore
import Testing
@testable import Stagehand
@testable import StagehandPlatform
import StagehandTestSupport

extension TileScenarioTests {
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
}
