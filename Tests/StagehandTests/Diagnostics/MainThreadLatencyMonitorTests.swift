import StagehandTestSupport
import Testing
@testable import Stagehand

@MainActor
@Test func latencyMonitorRestartedRightAfterStopKeepsOneSampler() async throws {
    let monitor = MainThreadLatencyMonitor()
    monitor.start()
    try await Task.sleep(for: .milliseconds(20))
    _ = monitor.stop()
    monitor.start()
    #expect(await waitUntil { monitor.liveSamplers == 1 })
    _ = monitor.stop()
    #expect(await waitUntil { monitor.liveSamplers == 0 })
}
