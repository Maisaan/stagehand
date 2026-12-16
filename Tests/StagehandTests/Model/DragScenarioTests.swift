import AppKit
import Carbon
import Testing
import StagehandCore
@testable import Stagehand
@testable import StagehandPlatform
import StagehandTestSupport

extension ModelScenarioTests {
    @MainActor
    struct Drag {
        @Test func aSwitchDuringADragAndDropSlidesButOneDuringAWindowDragYields() async {
            let harness = ModelHarness(windowIDs: ["a", "b", "c"], focused: "a")
            defer { harness.cleanUp() }
            harness.model.start()
            await harness.settle()

            harness.pointer.beginDragAndDrop()
            harness.model.navigate(.focusNext)
            await harness.settle()
            #expect(harness.model.state.focusedWindowID == "b")
            #expect(harness.events("ribbon_animation_completed").count == 1)
            #expect(harness.events("ribbon_motion_yielded_to_pointer").isEmpty)
            harness.pointer.release()

            harness.pointer.beginWindowDrag()
            harness.model.navigate(.focusNext)
            await harness.settle(timeout: .milliseconds(500))
            #expect(harness.events("ribbon_motion_yielded_to_pointer").count == 1)
            #expect(harness.events("ribbon_animation_completed").count == 1)
            harness.pointer.release()
            await harness.settle()
            #expect(harness.events("automatic_pause").isEmpty)
        }

        @Test func aSwipeIsIgnoredDuringAWindowDragButSwitchesDuringADragAndDrop() async {
            let harness = ModelHarness(windowIDs: ["a", "b", "c"], focused: "a")
            defer { harness.cleanUp() }
            harness.model.start()
            await harness.settle()
            let swipe = {
                harness.model.handleGesture(.began(axis: .horizontal, displacement: -0.02, mode: .plain))
                harness.model.handleGesture(.ended(displacement: -0.2, velocity: -1.5, action: .focusNext, mode: .plain))
            }

            harness.pointer.beginWindowDrag()
            swipe()
            harness.model.finishGesture(axis: .horizontal, displacement: -0.2, velocity: -1.5,
                                        recognizerAction: .focusNext, mode: .plain)
            await harness.settle(timeout: .milliseconds(500))
            #expect(harness.model.state.focusedWindowID == "a")
            #expect(harness.events("gesture_ignored_for_pointer").count == 2)
            harness.pointer.release()
            await harness.settle()

            harness.pointer.beginDragAndDrop()
            swipe()
            await harness.settle()
            #expect(harness.model.state.focusedWindowID == "b")
            harness.pointer.release()
        }

        @Test func aDragAndDropKeepsAPendingLayoutButAppliesNoWindowDrop() async {
            let harness = ModelHarness(windowIDs: ["a", "b", "c"], focused: "a")
            defer { harness.cleanUp() }
            harness.model.start()
            await harness.settle()
            let order = harness.model.state.currentSpace.windowIDs

            harness.pointer.beginWindowDrag()
            harness.model.pointerInteraction = StagehandModel.PointerInteraction(
                windowID: "a", placements: [], needsLayout: true)
            harness.model.refreshWindows()
            #expect(harness.model.pointerInteraction != nil)

            harness.pointer.dragChangeCount += 1
            let refreshes = harness.events("change_completed").count
            harness.model.refreshWindows()
            await harness.settle()
            #expect(harness.model.pointerInteraction == nil)
            #expect(harness.events("change_completed").count > refreshes)
            #expect(harness.model.state.currentSpace.windowIDs == order)
            harness.pointer.release()
        }

        @Test func aSwipePreviewStopsRetryingAWindowItCannotRead() async throws {
            let harness = ModelHarness(windowIDs: ["a", "b", "c"], focused: "a")
            defer { harness.cleanUp() }
            harness.model.start()
            await harness.settle()
            let display = try #require(harness.model.focusedDisplay)
            let base = harness.model.navigationFrames()
            let preview = { (displacement: Double) in
                _ = harness.model.gesturePreviewFrames(from: base, on: display, sharedEdges: [],
                                                       displacement: displacement)
            }
            func writes(to id: String) -> Int { harness.windows.setFrameCalls.filter { $0 == id }.count }

            harness.model.gestureBase = base
            harness.model.gesturePrepared = ["a"]
            harness.windows.refusesFrames = ["b"]
            harness.windows.unreadableFrames = ["b"]
            let startup = writes(to: "b")
            for displacement in [-0.05, -0.06, -0.07] { preview(displacement) }
            #expect(writes(to: "b") - startup == 1)

            harness.model.resetGestureTracking()
            harness.model.gestureBase = base
            harness.model.gesturePrepared = ["a"]
            harness.windows.unreadableFrames = []
            let before = writes(to: "b")
            for displacement in [-0.05, -0.06, -0.07] { preview(displacement) }
            #expect(writes(to: "b") - before == 3)
            harness.model.resetGestureTracking()
        }
    }
}
