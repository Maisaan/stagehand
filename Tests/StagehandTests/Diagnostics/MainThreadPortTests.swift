import Darwin
import Testing
@testable import Stagehand

private func portRightCount(of port: mach_port_t) -> mach_port_urefs_t {
    var references: mach_port_urefs_t = 0
    _ = mach_port_get_refs(mach_task_self_, port, MACH_PORT_RIGHT_SEND, &references)
    return references
}

@MainActor
@Test func samplingTheMainThreadTakesNoPortRightPerInstance() {
    let mainPort = pthread_mach_thread_np(pthread_self())
    let before = portRightCount(of: mainPort)
    let monitors = (0..<20).map { _ in MainThreadLatencyMonitor() }
    #expect(monitors.count == 20)
    #expect(portRightCount(of: mainPort) == before)
}
