import AppKit
import Testing
@testable import Stagehand
import StagehandPlatform

@MainActor
@Test func aPlaceholderTakesTheCornerOfTheWindowItStandsFor() throws {
    let window = NSWindow(contentRect: CGRect(x: 200, y: 200, width: 300, height: 200),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.orderFrontRegardless()
    defer { window.close() }
    let number = try #require(CGWindowID(exactly: window.windowNumber))
    let frame = CGRect(x: 0, y: 0, width: 300, height: 200)

    var corner = PlaceholderCorner()
    corner.read(windowNumber: number, isDialog: false)
    #expect(corner.displayedRadius(for: frame) == window.contentCornerRadius)

    var unknown = PlaceholderCorner()
    unknown.read(windowNumber: nil, isDialog: false)
    #expect(unknown.displayedRadius(for: frame) == WindowCornerRadius.fallback)
    #expect(unknown.displayedRadius(for: CGRect(x: 0, y: 0, width: 10, height: 10)) == 5)
}
