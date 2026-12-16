import Testing
@testable import Stagehand
import StagehandTestSupport

@MainActor
@Test func aRecoveryWarningAndItsRetryHintClearOnceRecoveryCompletes() {
    let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
    defer {
        harness.model.disarmRecoveryWatch()
        harness.cleanUp()
    }
    harness.windows.hasPendingRecovery = true
    harness.windows.pendingRecoveryWindowIDs = ["a"]
    harness.model.start()
    #expect(!harness.model.isRunning)
    let shown = harness.model.warning
    #expect(shown?.hasPrefix("Stagehand couldn't restore every window") == true)

    harness.model.extendWarning(with: " Press Start to retry.", otherwise: "unused")
    #expect(harness.model.warning == (shown ?? "") + " Press Start to retry.")

    harness.windows.recoveryReachable = true
    harness.model.retryRecovery(trigger: "test")
    #expect(harness.model.warning == nil)
}

@MainActor
@Test func anotherWarningStaysWhenRecoveryCompletes() {
    let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
    defer {
        harness.model.disarmRecoveryWatch()
        harness.cleanUp()
    }
    harness.windows.hasPendingRecovery = true
    harness.windows.pendingRecoveryWindowIDs = ["a"]
    harness.model.start()
    harness.model.warning = "Window sizes kept changing. Stagehand paused and restored your windows."

    harness.windows.recoveryReachable = true
    harness.model.retryRecovery(trigger: "test")
    #expect(harness.model.warning == "Window sizes kept changing. Stagehand paused and restored your windows.")
}
