import AppKit
import Testing
@testable import StagehandPlatform

@MainActor
private final class WindowWithoutAppKitCorner: NSWindow {
    override func value(forKey key: String) -> Any? {
        key == "_cornerRadius" ? nil : super.value(forKey: key)
    }
}

@MainActor
@Test func ownWindowWithoutAnAppKitCornerUsesTheCornerItsContentDraws() throws {
    let window = WindowWithoutAppKitCorner(
        contentRect: CGRect(x: 200, y: 200, width: 400, height: 300),
        styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false
    )
    window.isReleasedWhenClosed = false
    window.isOpaque = false
    window.backgroundColor = .clear
    window.orderFrontRegardless()
    defer { window.close() }

    #expect(window.nativeCornerRadius == nil)
    let windowNumber = try #require(CGWindowID(exactly: window.windowNumber))
    #expect(WindowCornerRadius.cornerRadius(windowNumber: windowNumber) == window.contentCornerRadius)
    #expect(window.contentCornerRadius == WindowCornerRadius.fallback)
}
