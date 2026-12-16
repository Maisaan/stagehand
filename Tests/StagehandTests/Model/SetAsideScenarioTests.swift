import Foundation
import Testing
import StagehandCore
@testable import Stagehand
@testable import StagehandPlatform
import StagehandTestSupport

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

    /// The frontmost app alone does not say which of its windows takes held keys: a switch
    /// to the sibling of a hung window the user is in must leave the app, not confirm focus.
    @Test func switchingToASiblingOfAHungWindowSetsTheAppAsideInsteadOfConfirmingFocus() async {
        let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
        defer { harness.cleanUp() }
        let hung = pid(harness, "a")
        let a = harness.windows.record(windowID: "a")!.frame
        harness.windows.addWindow("a2", pid: hung, frame: a.offsetBy(dx: 20, dy: 0))
        harness.model.start()
        await harness.settle()
        #expect(harness.model.state.currentSpace.windowIDs == ["a", "a2", "b"])
        harness.windows.notAnsweringPIDs = [hung]

        harness.model.navigate(.focusNext)
        await harness.settle()

        #expect(harness.model.isRunning)
        #expect(harness.events("automatic_pause").isEmpty)
        #expect(harness.model.state.currentSpace.windowIDs == ["b"])
        #expect(harness.model.state.focusedWindowID == "b")
    }

    @Test func parkingCannotSetAsideTheAppTheUserIsIn() async {
        let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
        defer { harness.cleanUp() }
        let hung = pid(harness, "a")
        let a = harness.windows.record(windowID: "a")!.frame
        harness.windows.addWindow("a2", pid: hung, frame: a.offsetBy(dx: 20, dy: 0))
        harness.model.start()
        await harness.settle()
        harness.windows.notAnsweringPIDs = [hung]

        #expect(!harness.model.dropUnavailableWindow("a2", reason: .notResponding, detectedBy: "parking"))
        #expect(harness.model.state.currentSpace.windowIDs == ["a", "a2", "b"])
        #expect(harness.model.dropUnavailableWindow("a2", reason: .notResponding, detectedBy: "focus"))
    }

    @Test func theNoticeFollowsTheAppsStillSetAside() async {
        let harness = ModelHarness(windowIDs: ["a", "b", "c"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()
        let b = pid(harness, "b"), c = pid(harness, "c")
        harness.windows.notAnsweringPIDs = [b, c]
        harness.model.setApplicationAside(pid: b, detectedBy: "test")
        harness.model.setApplicationAside(pid: c, detectedBy: "test")
        await harness.settle()
        #expect(harness.model.warning?.contains("aren't responding") == true)

        harness.windows.notAnsweringPIDs = [b]
        harness.model.applicationResponsivenessChanged(pid: c, change: .answeringAgain, after: .zero)
        #expect(harness.model.warning?.contains("isn't responding") == true)
        harness.model.applicationTerminated(pid: b)
        #expect(harness.model.warning == nil)
    }

    /// Another live Stagehand still owns the record (recoveryPID is nil): Start must wait.
    @Test func aRecordOwnedByAnotherStagehandStillBlocksStart() async {
        let harness = ModelHarness(windowIDs: ["a"], focused: "a")
        defer {
            harness.model.disarmRecoveryWatch()
            harness.cleanUp()
        }
        harness.windows.hasPendingRecovery = true
        harness.windows.pendingRecoveryWindowIDs = ["owned-elsewhere"]
        harness.windows.notAnsweringPIDs = [pid(harness, "a")]
        harness.model.start()
        await harness.settle()
        #expect(!harness.model.isRunning)
        #expect(harness.events("start_failed").count == 1)
    }
}
