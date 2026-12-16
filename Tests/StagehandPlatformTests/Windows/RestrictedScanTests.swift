import AppKit
import Testing
@testable import StagehandPlatform

@MainActor
@Test func aScanRestrictedToNamedAppsLeavesOutStagehandsOwnWindows() {
    let system = WindowSystem()
    let window = NSWindow(contentRect: CGRect(x: 200, y: 200, width: 400, height: 300),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.orderFront(nil)
    let id = system.registerOwnWindow(window: window)
    #expect(system.scanWindows().contains { $0.id == id })

    system.managedBundleIdentifiers = ["example.app"]

    #expect(!system.scanWindows().contains { $0.id == id })
}
