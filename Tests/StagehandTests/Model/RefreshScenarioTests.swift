import AppKit
import Carbon
import Testing
import StagehandCore
@testable import Stagehand
@testable import StagehandPlatform
import StagehandTestSupport

extension ModelScenarioTests {
    @MainActor
    struct Refresh {
        /// A change arriving while a refresh reads windows used to cancel that read and wait
        /// out the 100 ms debounce again (a launch on 2026-10-26 lost ~110 ms and a scan).
        /// Now the read is applied and one more scan follows at once.
        @Test func aChangeDuringARefreshScanKeepsItsResultAndScansAgain() async throws {
            let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
            defer { harness.cleanUp() }
            harness.model.start()
            await harness.settle()
            let scansBefore = harness.windows.offMainScans
            let windows = harness.windows
            windows.duringOffMainScan = {
                _ = windows.addWindow("new", pid: 300, frame: CGRect(x: 80, y: 60, width: 700, height: 500))
                windows.onChange?()
                windows.duringOffMainScan = {
                    #expect(harness.model.state.currentSpace.windowIDs.contains("new"))
                }
            }
            harness.model.scheduleRefresh(immediately: true)
            let refresh = try #require(harness.model.refreshTask)
            await refresh.value
            // Applying the new window queues a layout. Its completion can replace the
            // pending rescan with the post-layout refresh, which must see the first result.
            await harness.model.waitUntilIdle()
            await harness.model.refreshTask?.value
            #expect(harness.model.state.currentSpace.windowIDs.contains("new"))
            #expect(harness.windows.offMainScans - scansBefore == 2)
        }

        /// A new window is what an app launch waits for: it is scanned without the debounce
        /// that absorbs bursts of moves and resizes.
        @Test func aCreatedWindowIsScannedWithoutTheDebounce() async throws {
            let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
            defer { harness.cleanUp() }
            harness.model.start()
            await harness.settle()
            _ = harness.windows.addWindow("new", pid: 300, frame: CGRect(x: 80, y: 60, width: 700, height: 500))
            harness.windows.onWindowCreated?()
            #expect(harness.model.refreshImmediateGeneration == harness.model.refreshGeneration)
            let refresh = try #require(harness.model.refreshTask)
            await refresh.value
            #expect(harness.model.state.currentSpace.windowIDs.contains("new"))
        }

        /// An app's observer registration or focus change right after its new window used to
        /// restart the 100 ms debounce and delay the window's scan (2026-11-21 09:45:20 local).
        @Test func aChangeRightAfterAWindowIsCreatedDoesNotDelayItsScan() async throws {
            let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
            defer { harness.cleanUp() }
            harness.model.start()
            await harness.settle()
            _ = harness.windows.addWindow("new", pid: 300, frame: CGRect(x: 80, y: 60, width: 700, height: 500))
            harness.windows.onWindowCreated?()
            harness.windows.onChange?()
            #expect(harness.model.refreshImmediateGeneration == harness.model.refreshGeneration)
            let refresh = try #require(harness.model.refreshTask)
            await refresh.value
            #expect(harness.model.state.currentSpace.windowIDs.contains("new"))
        }

        /// Background scans are discarded when windows changed during the read. The
        /// refresh must try again rather than miss a newly opened window.
        @Test func aStaleBackgroundScanIsRetriedSoNewWindowsStillJoin() async {
            let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
            defer { harness.cleanUp() }
            harness.model.start()
            await harness.settle()
            let scansBefore = harness.windows.offMainScans

            harness.windows.addWindow("new", pid: 300, frame: CGRect(x: 80, y: 60, width: 700, height: 500))
            harness.windows.staleScansRemaining = 1
            harness.windows.onChange?()
            await harness.settle()
            await waitUntil { harness.model.state.currentSpace.windowIDs.contains("new") }

            #expect(harness.windows.offMainScans - scansBefore >= 2)
            #expect(harness.model.state.currentSpace.windowIDs.contains("new"))
            #expect(harness.events("automatic_pause").isEmpty)
        }

        /// Windows that keep changing under the background reader used to restart
        /// the 100 ms cycle forever. After a few stale reads one synchronous scan
        /// completes the refresh.
        @Test func repeatedStaleScansFallBackToASynchronousScan() async {
            let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
            defer { harness.cleanUp() }
            harness.model.start()
            await harness.settle()
            let scansBefore = harness.windows.offMainScans

            harness.windows.addWindow("new", pid: 300, frame: CGRect(x: 80, y: 60, width: 700, height: 500))
            harness.windows.staleScansRemaining = harness.model.refreshStaleScanFallback
            harness.windows.onChange?()
            await waitUntil { harness.model.state.currentSpace.windowIDs.contains("new") }
            await harness.settle()

            #expect(harness.model.state.currentSpace.windowIDs.contains("new"))
            #expect(harness.windows.offMainScans - scansBefore >= harness.model.refreshStaleScanFallback)
            #expect(harness.events("refresh_scan_fallback").count == 1)
            #expect(harness.events("refresh_starved").isEmpty)
            #expect(harness.events("automatic_pause").isEmpty)
        }

        @Test func aRefreshThatStaysBlockedLogsStarvationAndStopsPolling() async {
            let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
            defer { harness.cleanUp() }
            harness.model.start()
            await harness.settle()
            harness.model.refreshRetryLimit = 3
            let scansBefore = harness.windows.offMainScans

            // A gesture in progress blocks every refresh attempt.
            harness.model.gestureBase = [:]
            harness.windows.onChange?()
            await waitUntil { !harness.events("refresh_starved").isEmpty }
            try? await Task.sleep(for: .milliseconds(250))

            let starved = harness.events("refresh_starved")
            #expect(starved.count == 1)
            #expect((starved.first?["details"] as? [String: String])?["attempts"] == "3")
            #expect((starved.first?["details"] as? [String: String])?["gestureActive"] == "true")
            #expect(harness.windows.offMainScans == scansBefore)
            #expect(harness.model.isRunning)
            harness.model.gestureBase = nil
        }
    }
}
