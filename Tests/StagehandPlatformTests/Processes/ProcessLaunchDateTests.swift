import AppKit
import Testing
@testable import StagehandPlatform

@Test func kernelStartDateDescribesLiveProcesses() {
    let now = Date()
    let own = ProcessLaunchDate.kernelStartDate(pid: getpid())
    #expect(own != nil)
    #expect(own.map { $0 <= now && $0 > now.addingTimeInterval(-86_400) } == true)
    #expect(NSRunningApplication(processIdentifier: 1) == nil)
    #expect(ProcessLaunchDate.launchDate(pid: 1) != nil)
    #expect(ProcessLaunchDate.kernelStartDate(pid: 0) == nil)
    #expect(ProcessLaunchDate.kernelStartDate(pid: -1) == nil)
}

@Test func launchDateAlwaysDatesTheCurrentProcess() throws {
    let pid = getpid()
    let kernel = try #require(ProcessLaunchDate.kernelStartDate(pid: pid))
    let resolved = try #require(ProcessLaunchDate.launchDate(pid: pid))
    if let app = NSRunningApplication(processIdentifier: pid), let appKit = app.launchDate {
        #expect(resolved == appKit)
        #expect(abs(appKit.timeIntervalSince(kernel)) < 5)
        #expect(ProcessLaunchDate.launchDate(for: app) == appKit)
    } else {
        #expect(resolved == kernel)
    }
}

@Test func launchDateCoversAppsWithoutAppKitLaunchDate() throws {
    guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first,
          finder.launchDate == nil else { return }
    #expect(ProcessLaunchDate.launchDate(for: finder) != nil)
    #expect(ProcessLaunchDate.launchDate(pid: finder.processIdentifier) == ProcessLaunchDate.launchDate(for: finder))
}
