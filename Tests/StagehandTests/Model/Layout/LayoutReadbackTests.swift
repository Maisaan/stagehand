import AppKit
import Testing
@testable import Stagehand
@testable import StagehandPlatform
import StagehandTestSupport

@MainActor
@Suite(.serialized)
struct LayoutReadbackTests {
    private func endings(_ harness: ModelHarness, operation: String) -> [[String: String]] {
        harness.events("change_ended").compactMap { $0["details"] as? [String: String] }
            .filter { $0["operation"] == operation }
    }

    private func harnessWithASpaceToSwitchTo() async throws -> (ModelHarness, minimumWidth: CGFloat) {
        let harness = ModelHarness(windowIDs: ["a", "b", "c"], focused: "a")
        harness.model.start()
        await harness.settle()
        harness.model.navigate(.moveToSpace(index: 1, follow: false))
        await harness.settle()
        let minimumWidth = (try #require(harness.model.availableFrame).width * 0.9).rounded()
        harness.windows.minimumSizes = ["a": CGSize(width: minimumWidth, height: 1)]
        return (harness, minimumWidth)
    }

    @Test func aSlowFrameReadAfterFocusLeavesTheMainThreadFree() async throws {
        let (harness, wide) = try await harnessWithASpaceToSwitchTo()
        defer { harness.cleanUp() }
        #expect(harness.model.learnedMinimumWidths["a"] == nil)
        harness.windows.holdsFrameReadsOffMain = true

        harness.model.navigate(.nextSpace)
        await waitUntil { harness.windows.heldFrameReadCount > 0 }

        #expect(harness.windows.heldFrameReadCount == 1)
        #expect(harness.windows.frameReadsOffMain.last == ["a"])
        #expect(harness.windows.focused == "a")
        let otherWorkRan = await Task { @MainActor in true }.value
        #expect(otherWorkRan)
        #expect(harness.model.changes.isProcessing)

        harness.windows.holdsFrameReadsOffMain = false
        harness.windows.releaseHeldFrameReads()
        await harness.settle()

        #expect(harness.model.isRunning)
        #expect(harness.events("automatic_pause").isEmpty)
        #expect(harness.model.state.activeSpaceIndex == 1)
        #expect(harness.model.learnedMinimumWidths["a"] == wide)
        #expect(harness.overlays.borderVisibility.last == true)
        #expect(endings(harness, operation: "action.nextSpace").isEmpty)
    }

    enum Interruption: CaseIterable {
        case pause, desktopChange
    }

    @Test(arguments: Interruption.allCases)
    func anInterruptionDuringTheReadAfterFocusEndsTheSwitchWithoutApplyingIt(_ interruption: Interruption) async throws {
        let (harness, _) = try await harnessWithASpaceToSwitchTo()
        defer { harness.cleanUp() }
        harness.windows.holdsFrameReadsOffMain = true

        harness.model.navigate(.nextSpace)
        await waitUntil { harness.windows.heldFrameReadCount > 0 }
        #expect(harness.windows.heldFrameReadCount == 1)
        switch interruption {
        case .pause:
            harness.model.pause()
        case .desktopChange:
            harness.desktop.id = nil
            harness.model.nativeDesktopChanged()
        }
        let readsBeforeRelease = harness.windows.frameReadsOffMain.count
        let writesBeforeRelease = harness.windows.setFrameCalls.count
        let borderBeforeRelease = harness.overlays.borderVisibility

        harness.windows.holdsFrameReadsOffMain = false
        harness.windows.releaseHeldFrameReads()
        await harness.settle()

        let ended = endings(harness, operation: "action.nextSpace")
        #expect(ended.map { $0["outcome"] } == ["interrupted"])
        #expect(harness.model.learnedMinimumWidths["a"] == nil)
        #expect(harness.windows.frameReadsOffMain.count == readsBeforeRelease)
        #expect(harness.windows.setFrameCalls.count == writesBeforeRelease)
        #expect(harness.overlays.borderVisibility == borderBeforeRelease)
        #expect(harness.events("layout_failed").isEmpty)
    }

    @Test func aPauseDuringTheReadAfterMotionEndsTheSwitchWithoutCorrectingOrBordering() async {
        let harness = ModelHarness(windowIDs: ["a", "b", "c"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()
        harness.windows.holdsFrameReadsOffMain = true

        harness.model.navigate(.focusNext)
        await waitUntil { harness.windows.heldFrameReadCount > 0 }
        #expect(harness.windows.frameReadsOffMain.last == ["b"])
        #expect(harness.windows.focused == "b")
        #expect(harness.events("ribbon_animation_completed").count == 1)
        harness.model.pause()
        let writesBeforeRelease = harness.windows.setFrameCalls.count
        let borderBeforeRelease = harness.overlays.borderVisibility

        harness.windows.holdsFrameReadsOffMain = false
        harness.windows.releaseHeldFrameReads()
        await harness.settle()

        #expect(endings(harness, operation: "action.focusNext").map { $0["outcome"] } == ["interrupted"])
        #expect(harness.windows.setFrameCalls.count == writesBeforeRelease)
        #expect(harness.overlays.borderVisibility == borderBeforeRelease)
    }

    @Test func aPauseDuringSettledPositionReadEndsTheSwitchWithoutWritingFrames() async {
        let harness = ModelHarness(windowIDs: ["a", "b", "c"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()
        harness.windows.holdsObservedFrameReadsOffMain = true

        harness.model.navigate(.focusNext)
        await waitUntil { harness.windows.heldObservedFrameReadCount > 0 }
        #expect(harness.windows.heldObservedFrameReadCount == 1)
        harness.model.pause()
        let writesBeforeRelease = harness.windows.setFrameCalls.count

        harness.windows.holdsObservedFrameReadsOffMain = false
        harness.windows.releaseHeldObservedFrameReads()
        await harness.settle()

        #expect(endings(harness, operation: "action.focusNext").map { $0["outcome"] } == ["interrupted"])
        #expect(harness.windows.setFrameCalls.count == writesBeforeRelease)
    }

    @Test func onlyTheFocusedBorderedWindowWantsFrameChanges() async {
        let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()

        #expect(harness.windows.windowWantingFrameChanges?() == "a")
        harness.model.pause()
        #expect(harness.windows.windowWantingFrameChanges?() == nil)
    }
}
