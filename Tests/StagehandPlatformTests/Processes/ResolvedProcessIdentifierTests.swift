import AppKit
import Testing
@testable import StagehandPlatform

@Test func processLookupByExecutablePathFindsTheRunningProcess() throws {
    let pid = getpid()
    let path = try #require(ProcessIdentifierResolver.executablePath(pid: pid))
    let started = ProcessLaunchDate.kernelStartDate(pid: pid)
    #expect(ProcessIdentifierResolver.findProcess(path: path, launchDate: started) == pid)
    #expect(ProcessIdentifierResolver.findProcess(path: path + ".missing", launchDate: nil) == nil)
}
