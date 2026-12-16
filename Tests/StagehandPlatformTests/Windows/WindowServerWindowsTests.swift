import AppKit
import Testing
@testable import StagehandPlatform

@Test func theSeparateConnectionIsNotTheMainOne() throws {
    let separate = try #require(WindowServerWindows.separateConnection)
    #expect(separate.connection != SkyLight.connection())
}

@MainActor
@Test func aNewWindowIsListedWithItsOwnerLevelAndFrameAsThePublicListReportsIt() throws {
    let window = NSWindow(contentRect: CGRect(x: 220, y: 220, width: 320, height: 240),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.animationBehavior = .none
    window.orderFrontRegardless()
    defer { window.close() }
    CATransaction.flush()

    let number = try #require(CGWindowID(exactly: window.windowNumber))
    let published = try #require(WindowServerWindows.publicList(.optionOnScreenOnly).first { $0.number == number })
    #expect(published.frame.size == CGSize(width: 320, height: 240))
    #expect(WindowServerWindows.onScreenFrontToBack().first { $0.number == number } == published)
    #expect(WindowServerWindows.all().first { $0.number == number } == published)
}

@Test func desktopWindowsAreLeftOutOfTheOnScreenList() {
    #expect(WindowServerWindows.onScreenFrontToBack().allSatisfy {
        $0.level > Int(CGWindowLevelForKey(.desktopIconWindow))
    })
}
