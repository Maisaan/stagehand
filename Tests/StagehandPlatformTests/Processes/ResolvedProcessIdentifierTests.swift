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

@Test func processLookupHandlesConcurrentCallsWithoutDeadlock() async throws {
    let pid = getpid()
    let path = try #require(ProcessIdentifierResolver.executablePath(pid: pid))
    let started = ProcessLaunchDate.kernelStartDate(pid: pid)
    await withTaskGroup(of: pid_t?.self) { group in
        for _ in 0..<4 {
            group.addTask { ProcessIdentifierResolver.findProcess(path: path, launchDate: started) }
        }
        for await found in group {
            #expect(found == pid)
        }
    }
}
