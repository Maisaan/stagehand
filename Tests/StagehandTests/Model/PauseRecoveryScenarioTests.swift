import AppKit
import Carbon
import Testing
import StagehandCore
@testable import Stagehand
@testable import StagehandPlatform
import StagehandTestSupport

extension ModelScenarioTests {
    @MainActor
    struct PauseRecovery {
        /// Quitting while away from the Desktop (2026-10-26 11:56Z, behind the lock screen)
        /// could restore no window, and nothing tried again until Start: seven windows stayed
        /// parked. The quit now restores once without retries, records how the session ended,
        /// and the paused model retries recovery when the user is back, then starts only if
        /// the session ended by quitting.
        @Test func recoveryLeftByAQuitWhileAwayIsRetriedOnReturnAndThenStarts() async {
            let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
            defer {
                harness.model.disarmRecoveryWatch()
                harness.cleanUp()
            }
            harness.model.start()
            await harness.settle()
            harness.desktop.id = nil
            harness.model.nativeDesktopChanged()
            #expect(harness.model.isSuspended)
            harness.windows.hasPendingRecovery = true
            harness.windows.pendingRecoveryWindowIDs = ["a", "b"]
            harness.model.stop(reason: "application_termination", automatic: false)
            #expect(harness.windows.stopsWhileAway == 1)
            #expect(harness.model.lastSessionEnd == "application_termination")
            #expect(harness.events("restore_deferred").count == 1)
            #expect(harness.model.recoveryWatchTask != nil)

            // Still away: nothing recovers, nothing starts.
            harness.model.startAfterRecovery = true
            harness.model.retryRecovery(trigger: "test")
            #expect(!harness.model.isRunning)

            // Back on the Desktop: recovery completes and Stagehand starts.
            harness.desktop.id = 1
            harness.windows.recoveryReachable = true
            harness.model.retryRecovery(trigger: "test")
            await harness.settle()
            #expect(harness.model.isRunning)
            #expect(harness.model.recoveryWatchTask == nil)
            #expect(harness.events("recovery_completed_start").count == 1)
            #expect(harness.model.lastSessionEnd == nil)
        }

        /// After a pause, recovery on return puts the windows back but Stagehand stays paused.
        @Test func recoveryAfterAPauseWhileAwayDoesNotStart() async {
            let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
            defer {
                harness.model.disarmRecoveryWatch()
                harness.cleanUp()
            }
            harness.model.start()
            await harness.settle()
            harness.windows.hasPendingRecovery = true
            harness.windows.pendingRecoveryWindowIDs = ["a"]
            harness.model.stop(reason: "manual", automatic: false)
            #expect(harness.model.recoveryWatchTask != nil)
            harness.windows.recoveryReachable = true
            harness.model.retryRecovery(trigger: "test")
            #expect(!harness.windows.hasPendingRecovery)
            #expect(harness.model.recoveryWatchTask == nil)
            #expect(!harness.model.isRunning)
        }

        /// Quitting and relaunching Stagehand while apps keep running must return
        /// windows to their spaces and order.
        @Test func relaunchRestoresTheSavedLayoutOfStillRunningWindows() async {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("stagehand-layout-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: url) }
            let launchDate = Date(timeIntervalSinceReferenceDate: 1_000)
            let store = WorkspaceLayoutStore(url: url, launchDate: { _ in launchDate })

            let first = ModelHarness(windowIDs: ["a", "b", "c"], focused: "a", layoutStore: store)
            first.model.start()
            await first.settle()
            first.model.navigate(.reorderNext)
            await first.settle()
            first.model.navigate(.shareToSpace(index: 2))
            await first.settle()
            first.model.shutDown()
            let saved = first.model.state
            first.cleanUp()
            #expect(saved.spaces[0].windowIDs == ["b", "a", "c"])
            #expect(saved.spaces[2].windowIDs == ["a"])

            let second = ModelHarness(windowIDs: ["a", "b", "c"], focused: "a", layoutStore: store)
            defer { second.cleanUp() }
            second.model.start()
            await second.settle()
            #expect(second.model.state.spaces.map(\.windowIDs) == saved.spaces.map(\.windowIDs))
            #expect(second.events("layout_restored").count == 1)

            let relaunchedApps = ModelHarness(
                windowIDs: ["a", "b", "c"], focused: "a",
                layoutStore: WorkspaceLayoutStore(url: url, launchDate: { _ in launchDate.addingTimeInterval(1) })
            )
            defer { relaunchedApps.cleanUp() }
            relaunchedApps.model.start()
            await relaunchedApps.settle()
            #expect(relaunchedApps.events("layout_restored").isEmpty)
            #expect(relaunchedApps.model.state.spaces[2].windowIDs.isEmpty)
        }

        /// The dangerous opposite: a live window that refuses focus must still pause
        /// and restore every window, rather than being skipped.
        @Test func aLiveWindowThatRefusesFocusStillPausesAndRestoresFrames() async {
            let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
            defer { harness.cleanUp() }
            let originals = harness.windows.windows.mapValues(\.original)
            harness.model.start()
            await harness.settle()
            harness.windows.refusesFocus = ["b"]

            harness.model.navigate(.focusNext)
            // Stop at the pause; the automatic resume retries 100 ms later.
            await waitUntil { !harness.events("automatic_pause").isEmpty }

            let pause = harness.events("automatic_pause").first?["details"] as? [String: String]
            #expect(pause?["reason"] == "focus_confirmation_failed")
            #expect(harness.events("window_unavailable_detected").isEmpty)
            #expect(harness.windows.windows.mapValues(\.frame) == originals)
            #expect(harness.overlays.warnings.contains { $0.contains("paused and restored") })
        }

        /// A pause during an interrupted switch resumes the layout from before it.
        @Test func pauseAndResumeRestoresTheLayoutAndOmitsClosedWindows() async {
            let harness = ModelHarness(windowIDs: ["a", "b", "c"], focused: "a")
            defer { harness.cleanUp() }
            harness.model.start()
            await harness.settle()
            harness.model.navigate(.shareToSpace(index: 2))
            await harness.settle()
            let layout = harness.model.state

            harness.model.pause()
            harness.windows.close("c")
            harness.model.start()
            await harness.settle()

            #expect(harness.model.state.spaces[2].windowIDs == layout.spaces[2].windowIDs.filter { $0 != "c" })
            #expect(harness.model.state.spaces[0].windowIDs == layout.spaces[0].windowIDs.filter { $0 != "c" })
        }

        /// README: after an automatic pause Stagehand tries to resume once after
        /// 100 ms. The retry must happen exactly once and clear the warning when
        /// it succeeds.
        @Test func anAutomaticPauseResumesOnceAndClearsTheWarning() async {
            let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
            defer { harness.cleanUp() }
            harness.model.start()
            await harness.settle()
            harness.windows.refusesFocus = ["b"]

            harness.model.navigate(.focusNext)
            await harness.settle()

            #expect(harness.model.isRunning)
            #expect(harness.events("automatic_pause").count == 1)
            #expect(harness.events("automatic_resume_attempt").count == 1)
            #expect(harness.events("automatic_resume_succeeded").count == 1)
            #expect(harness.events("automatic_resume_failed").isEmpty)
            #expect(harness.model.warning == nil)
            #expect(harness.model.state.focusedWindowID == "a")
            #expect(harness.model.automaticResumeTask == nil)
        }

        /// If the resume fails too, Stagehand stays paused with frames restored and
        /// tells the user to press Start; it must not keep retrying.
        @Test func aSecondFailureStaysPausedWithARetryWarning() async {
            let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
            defer { harness.cleanUp() }
            let originals = harness.windows.windows.mapValues(\.original)
            harness.model.start()
            await harness.settle()
            harness.windows.refusesFocus = ["a", "b"]
            harness.windows.setFocus("elsewhere")

            harness.model.navigate(.focusNext)
            await harness.settle()
            #expect(await waitUntil { harness.events("automatic_pause").count == 2 })
            try? await Task.sleep(for: .milliseconds(300))

            #expect(!harness.model.isRunning)
            #expect(harness.events("automatic_pause").count == 2)
            #expect(harness.events("automatic_resume_attempt").count == 1)
            #expect(harness.events("automatic_resume_succeeded").isEmpty)
            #expect(harness.model.warning?.hasSuffix("Press Start to retry.") == true)
            #expect(harness.overlays.warnings.last?.hasSuffix("Press Start to retry.") == true)
            #expect(harness.windows.windows.mapValues(\.frame) == originals)

            // A manual Start resets the single-retry budget.
            harness.windows.refusesFocus = []
            harness.windows.setFocus("a")
            harness.model.start()
            await harness.settle()
            #expect(harness.model.isRunning)
            #expect(harness.model.warning == nil)
        }

        /// Pausing returns windows to their frames from before Stagehand. Resuming
        /// must lay them out at the heights chosen while Stagehand ran, as it does
        /// for widths, not at those older heights.
        @Test func resumingKeepsTheHeightChosenBeforeThePause() async {
            let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
            defer { harness.cleanUp() }
            harness.model.start()
            await harness.settle()
            let original = harness.windows.windows["a"]!.original.height
            harness.model.navigate(.shrinkHeight)
            await harness.settle()
            let chosen = harness.windows.windows["a"]!.frame.height
            #expect(chosen < original)

            harness.model.pause()
            #expect(harness.windows.windows["a"]!.frame.height == original)
            harness.model.start()
            await harness.settle()

            #expect(harness.windows.windows["a"]!.frame.height == chosen)
        }
    }
}
