import AppKit
import Testing
@testable import Stagehand
import StagehandCore
@testable import StagehandPlatform

private func record(_ id: String) -> WindowRecord {
    WindowRecord(id: id, appName: "App", title: id, bundleIdentifier: "test.app", pid: 1,
                 frame: CGRect(x: 0, y: 0, width: 100, height: 100), isResizable: true)
}

private let records = Dictionary(uniqueKeysWithValues: ["a", "b", "c"].map { ($0, record($0)) })

@Test func aSpaceWithAFocusedWindowHasNoDesktopCard() {
    let space = SpaceState(windowIDs: ["a", "b"], focusedWindowID: "a")
    #expect(DesktopCardContent(space: space, spaceIndex: 0, records: records) == nil)
}

@Test func theDesktopCardNamesThePanelThatHasTheKeyboard() throws {
    var state = WorkspaceState(spaces: [SpaceState(windowIDs: ["a", "b"], focusedWindowID: "a")])
    #expect(state.apply(.focusPrevious) && state.focusedEdge == .start)
    let start = try #require(DesktopCardContent(space: state.spaces[0], spaceIndex: 0, records: records))
    #expect(start.place == .start && start.spaceNumber == 1 && start.label == "Desktop")
    #expect(start.tiles.flatMap(\.windows).map(\.id) == ["a", "b"])

    #expect(state.apply(.focusNext) && state.apply(.focusNext) && state.apply(.focusNext) && state.focusedEdge == .end)
    #expect(DesktopCardContent(space: state.spaces[0], spaceIndex: 0, records: records)?.place == .end)
}

@Test func anEmptySpaceHasOneSlotAndANarrowerCard() throws {
    let empty = try #require(DesktopCardContent(space: SpaceState(windowIDs: []), spaceIndex: 2, records: records))
    #expect(empty.place == .emptySpace && empty.spaceNumber == 3 && empty.label == "Empty space")
    #expect(empty.panelSlotCount == 1)

    var state = WorkspaceState(spaces: [SpaceState(windowIDs: ["a"], focusedWindowID: "a")])
    #expect(state.apply(.focusNext) && state.focusedEdge == .end)
    let panel = try #require(DesktopCardContent(space: state.spaces[0], spaceIndex: 0, records: records))
    let oneSlotAndOneIconWithTheirGaps: CGFloat = 2 * (32 + 4)
    #expect(panel.width - empty.width == oneSlotAndOneIconWithTheirGaps)
}

@MainActor
struct DesktopCardSettleTests {
    @Test func navigationPastTheLastWindowSettlesTheCardsWithTheEndPanelFocused() async {
        let harness = ModelHarness(windowIDs: ["a", "b"], focused: "b")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()
        #expect(harness.overlays.lastDesktopCardSettle?.focusedWindowID == "b")

        harness.model.navigate(.focusNext)
        await harness.settle()

        #expect(harness.model.state.focusedEdge == .end)
        #expect(harness.overlays.lastDesktopCardSettle?.focusedEdge == .end)
    }
}
