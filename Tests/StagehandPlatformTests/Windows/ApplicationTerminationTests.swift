import ApplicationServices
import CoreGraphics
import Testing
@testable import StagehandPlatform

@MainActor
@Test func aTerminatedAppLeavesNoOwnedWindowsBehind() {
    let terminatedPID: pid_t = 999_991
    let otherPID: pid_t = 999_992
    let system = WindowSystem()
    let parentID = "\(terminatedPID):17"
    system.windows[parentID] = WindowSystem.TrackedWindow(
        element: AXUIElementCreateApplication(terminatedPID), windowNumber: 17,
        record: WindowRecord(id: parentID, appName: "Example", title: "", bundleIdentifier: "example.app",
                             pid: terminatedPID, frame: CGRect(x: 0, y: 0, width: 400, height: 300),
                             isResizable: true))
    system.ownedWindows = [
        WindowSystem.OwnedWindow(element: AXUIElementCreateApplication(terminatedPID), parentID: "\(otherPID):3"),
        WindowSystem.OwnedWindow(element: AXUIElementCreateApplication(otherPID), parentID: parentID),
        WindowSystem.OwnedWindow(element: AXUIElementCreateApplication(otherPID), parentID: "\(otherPID):3")
    ]

    system.applicationTerminated(pid: terminatedPID)

    #expect(system.windows[parentID] == nil)
    #expect(system.ownedWindows.map(\.parentID) == ["\(otherPID):3"])
    #expect(system.ownedWindows.allSatisfy { AccessibilityValues.pid(of: $0.element) == otherPID })
}
