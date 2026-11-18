import Foundation
import Testing
import StagehandCore
@testable import Stagehand
@testable import StagehandPlatform

/// An app that stops answering Accessibility (Terminal, 2026-11-18) paused Stagehand
/// and blocked Start until it answered, leaving every other app unmanaged.
@MainActor
@Suite(.serialized)
struct SetAsideScenarioTests {
    private func pid(_ harness: ModelHarness, _ id: String) -> pid_t {
        harness.windows.record(windowID: id)!.pid
    }

    @Test func navigatingOntoAnAppThatStoppedAnsweringSetsItAsideInsteadOfPausing() async {
        let harness = ModelHarness(windowIDs: ["a", "b", "c"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()
        let hung = pid(harness, "b")
        harness.windows.notAnsweringPIDs = [hung]

        harness.model.navigate(.focusNext)
        await harness.settle()

        #expect(harness.model.isRunning)
        #expect(harness.events("automatic_pause").isEmpty)
        #expect(harness.events("application_set_aside").count == 1)
        #expect(!harness.model.state.spaces.contains { $0.windowIDs.contains("b") })
        #expect(harness.model.state.focusedWindowID == "a")
        #expect(harness.model.warning?.contains("isn't responding") == true)

        // A refresh while it is still hung does not bring it back.
        harness.model.refreshWindows()
        await harness.settle()
        #expect(!harness.model.state.currentSpace.windowIDs.contains("b"))

        harness.windows.notAnsweringPIDs = []
        harness.model.applicationResponsivenessChanged(pid: hung, change: .answeringAgain, after: .zero)
        await harness.settle()
        #expect(harness.model.state.currentSpace.windowIDs == ["a", "b", "c"])
        #expect(harness.model.state.focusedWindowID == "a")
        #expect(harness.model.warning == nil)
        #expect(harness.events("application_rejoined").count == 1)
    }

    @Test func anAppMarkedWhileTheUserIsInItKeepsItsWindowsUntilNavigationLeaves() async {
        let harness = ModelHarness(windowIDs: ["a", "b", "c"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()
        let other = pid(harness, "c"), current = pid(harness, "a")
        harness.windows.notAnsweringPIDs = [other, current]

        harness.model.applicationResponsivenessChanged(pid: current, change: .notAnswering, after: .zero)
        harness.model.applicationResponsivenessChanged(pid: other, change: .notAnswering, after: .zero)
        await harness.settle()
        #expect(harness.model.state.currentSpace.windowIDs == ["a", "b"])

        harness.model.navigate(.focusNext)
        await harness.settle()
        #expect(harness.model.isRunning)
        #expect(harness.model.state.focusedWindowID == "b")
        #expect(harness.model.state.currentSpace.windowIDs == ["b"])
        #expect(harness.events("automatic_pause").isEmpty)
    }

    @Test func startSucceedsWhenOnlyAnAppThatStoppedAnsweringHasWindowsToRecover() async {
        let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
        defer {
            harness.model.disarmRecoveryWatch()
            harness.cleanUp()
        }
        let hung = pid(harness, "b")
        harness.windows.hasPendingRecovery = true
        harness.windows.pendingRecoveryWindowIDs = ["parked"]
        harness.windows.recoveryPIDs = ["parked": hung]

        harness.model.start()
        await harness.settle()
        #expect(!harness.model.isRunning)
        #expect(harness.events("start_failed").count == 1)

        harness.windows.notAnsweringPIDs = [hung]
        harness.model.start()
        await harness.settle()
        #expect(harness.model.isRunning)
        #expect(harness.events("start_with_applications_set_aside").count == 1)
        #expect(!harness.model.state.currentSpace.windowIDs.contains("b"))

        harness.windows.notAnsweringPIDs = []
        harness.model.applicationResponsivenessChanged(pid: hung, change: .answeringAgain, after: .zero)
        await harness.settle()
        #expect(harness.model.state.currentSpace.windowIDs.contains("b"))
        #expect(harness.model.warning == nil)
    }
}
