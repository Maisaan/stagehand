import AppKit
import Testing
@testable import Stagehand
import StagehandPlatform

@MainActor
@Test func aSquareOrdinaryWindowIsReportedOnceAndADialogNever() throws {
    let window = NSWindow(contentRect: CGRect(x: 200, y: 200, width: 300, height: 200),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.orderFrontRegardless()
    defer { window.close() }
    let number = try #require(CGWindowID(exactly: window.windowNumber))
    try #require(WindowCornerRadius.cornerRadius(windowNumber: number) == 0)

    var reports: [(String, CGSize)] = []
    let border = FocusBorderController(
        overlays: FakeOverlays(),
        windowNumber: { _ in number },
        isDialog: { $0 == "dialog" },
        reportSquareWindow: { reports.append(($0, $1)) }
    )
    let frame = CGRect(x: 0, y: 0, width: 300, height: 200)
    border.show(windowID: "plain", frame: frame, color: .white)
    border.show(windowID: "plain", frame: frame, color: .white)
    border.show(windowID: "dialog", frame: frame, color: .white)

    #expect(reports.count == 1)
    #expect(reports.first?.0 == "plain")
    #expect(reports.first?.1 == frame.size)
}
