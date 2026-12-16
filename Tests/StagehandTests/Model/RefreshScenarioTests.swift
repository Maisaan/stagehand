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
            await harness.model.waitUntilIdle()
            await harness.model.refreshTask?.value
            #expect(harness.model.state.currentSpace.windowIDs.contains("new"))
            #expect(harness.windows.offMainScans - scansBefore == 2)
        }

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
