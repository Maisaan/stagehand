import CoreGraphics
import Foundation
import Testing
@testable import StagehandCore
import StagehandTestSupport

// MARK: - Stack layout

private let viewport = CGRect(x: 0, y: 40, width: 1_000, height: 700)

@Test func aStackFillsTheHeightSplitByWeightWithAVerticalGap() throws {
    let equal = WorkspaceState.stacked([["a", "b"]], focus: "a", widths: [0.5])
    let placements = WindowLayout.placements(for: equal, availableFrame: viewport, gap: 10, paneGap: 10)
    #expect(try #require(placements.frame(of: "a")) == CGRect(x: 250, y: 40, width: 500, height: 345))
    #expect(try #require(placements.frame(of: "b")) == CGRect(x: 250, y: 395, width: 500, height: 345))

    let weighted = WorkspaceState(spaces: [SpaceState(tiles: [
        Tile(stacking: ["a", "b", "c"], widthFraction: 0.5, weights: [2, 1, 1])
    ])])
    let thirds = WindowLayout.placements(for: weighted, availableFrame: viewport, gap: 20, paneGap: 20)
    #expect(try #require(thirds.frame(of: "a")).height == 330)
    #expect(try #require(thirds.frame(of: "b")) == CGRect(x: 250, y: 390, width: 500, height: 165))
    #expect(try #require(thirds.frame(of: "c")).maxY == viewport.maxY)
}

@Test func aNegativeGapOverlapsTilesButNotStackMembers() throws {
    let state = WorkspaceState.stacked([["a"], ["b", "c"]], focus: "b", widths: [0.5, 0.5])
    let placements = WindowLayout.placements(for: state, availableFrame: viewport, gap: -100, paneGap: 0)
    #expect(try #require(placements.frame(of: "b")).minX == #require(placements.frame(of: "a")).maxX - 100)
    #expect(try #require(placements.frame(of: "b")).height == 350)
    #expect(try #require(placements.frame(of: "c")).minY == #require(placements.frame(of: "b")).maxY)
}

@Test func anObservedMemberHeightIsKeptAndTheOthersShareTheRest() throws {
    let state = WorkspaceState.stacked([["a", "b", "c"]], focus: "a")
    let placements = WindowLayout.placements(for: state, availableFrame: viewport, gap: 10, paneGap: 10,
                                             observedHeights: ["b": 380])
    #expect(try #require(placements.frame(of: "a")).height == 150)
    #expect(try #require(placements.frame(of: "b")).height == 380)
    #expect(try #require(placements.frame(of: "c")).maxY == viewport.maxY)

    // Windows shorter than their panes are centered in them.
    let short = WindowLayout.placements(for: WorkspaceState.stacked([["a", "b"]]), availableFrame: viewport, gap: 10, paneGap: 10,
                                        observedHeights: ["a": 200, "b": 200])
    #expect(try #require(short.frame(of: "a")) == CGRect(x: 25, y: viewport.minY + 72.5, width: 950, height: 200))
    #expect(try #require(short.frame(of: "b")).midY == viewport.maxY - 172.5)
}

@Test func aStackIsAsWideAsItsWidestPaneAndNarrowerWindowsAreCentered() throws {
    let state = WorkspaceState.stacked([["a", "b"], ["c"]], focus: "a", widths: [0.5, 0.5])
    let placements = WindowLayout.placements(for: state, availableFrame: viewport, gap: 10, paneGap: 10,
                                             observedWidths: ["a": 420, "b": 610])
    #expect(try #require(placements.frame(of: "a")).midX == #require(placements.frame(of: "b")).midX)
    #expect(try #require(placements.frame(of: "a")).width == 420)
    #expect(try #require(placements.frame(of: "b")).minX == 0)
    #expect(try #require(placements.frame(of: "c")).minX == #require(placements.frame(of: "b")).maxX + 10)
}

@Test func focusInsideATileDoesNotScrollTheRibbon() throws {
    var state = WorkspaceState.stacked([["a"], ["b", "c"], ["d"]], focus: "c", widths: [0.8, 0.8, 0.8])
    let lower = WindowLayout.placements(for: state, availableFrame: viewport)
    state.focusPane(direction: .up)
    let upper = WindowLayout.placements(for: state, availableFrame: viewport)
    #expect(lower.map(\.frame) == upper.map(\.frame))
    #expect(upper.filter(\.isFocused).map(\.windowID) == ["b"])
    #expect(try #require(upper.frame(of: "b")).minX == viewport.minX)
}

@Test func preferredHeightsApplyOnlyToALoneWindow() throws {
    let state = WorkspaceState.stacked([["a", "b"], ["c"]], focus: "a")
    let placements = WindowLayout.placements(for: state, availableFrame: viewport, gap: 0, paneGap: 0,
                                             preferredHeights: ["a": 300, "c": 300])
    #expect(try #require(placements.frame(of: "a")).height == 350)
    #expect(try #require(placements.frame(of: "c")).height == 300)
}
