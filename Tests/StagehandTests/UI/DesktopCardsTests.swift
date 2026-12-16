import Testing
@testable import Stagehand
import StagehandCore
import StagehandTestSupport

@Test func onlyAnEmptySpaceGetsADesktopCard() {
    let space = SpaceState(windowIDs: ["a", "b"], focusedWindowID: "a")
    #expect(DesktopCardContent(space: space, spaceIndex: 0) == nil)
    #expect(DesktopCardContent(space: SpaceState(), spaceIndex: 2)?.spaceNumber == 3)
}

@MainActor
struct DesktopCardSettleTests {
    @Test func steppingDownSettlesTheCardOnTheEmptySpace() async {
        let harness = ModelHarness(windowIDs: ["a", "b"], focused: "b")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()
        #expect(harness.overlays.lastDesktopCardSettle?.focusedWindowID == "b")

        harness.model.navigate(.focusPaneBelow)
        await harness.settle()

        #expect(harness.overlays.lastDesktopCardSettle?.activeSpaceIndex == 1)
        #expect(harness.overlays.lastDesktopCardSettle?.currentSpace.tiles.isEmpty == true)
    }
}
