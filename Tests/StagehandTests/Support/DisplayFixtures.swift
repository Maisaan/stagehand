import AppKit
import StagehandCore
@testable import Stagehand
@testable import StagehandPlatform
import StagehandTestSupport

extension ScreenDescription {
    /// The first screen's geometry as a built-in display, so tests run the same on a Mac without one.
    @MainActor static var testBuiltIn: ScreenDescription {
        let screen = NSScreen.screens.first
        return ScreenDescription(
            id: DisplayID(rawValue: "B0000000-0000-0000-0000-000000000001"), number: 1,
            frame: screen?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 875),
            isBuiltIn: true, backingScaleFactor: screen?.backingScaleFactor ?? 2, maximumFramesPerSecond: 120)
    }

    static func external(number: CGDirectDisplayID, frame: CGRect, visibleFrame: CGRect? = nil,
                         backingScaleFactor: CGFloat = 1) -> ScreenDescription {
        ScreenDescription(id: DisplayID(rawValue: String(format: "E%07X-0000-0000-0000-000000000000", number)),
                          number: number, frame: frame, visibleFrame: visibleFrame ?? frame, isBuiltIn: false,
                          backingScaleFactor: backingScaleFactor, maximumFramesPerSecond: 60)
    }
}

extension DisplayArrangement {
    @MainActor static var testBuiltIn: DisplayArrangement { DisplayArrangement(screens: [.testBuiltIn]) }
    /// A 1920 × 1080 external display touching the built-in display's right edge.
    @MainActor static var builtInBesideExternal: DisplayArrangement {
        let builtIn = ScreenDescription.testBuiltIn
        return DisplayArrangement(screens: [builtIn, .external(
            number: 2,
            frame: CGRect(x: builtIn.frame.maxX, y: builtIn.frame.minY, width: 1920, height: 1080),
            visibleFrame: CGRect(x: builtIn.frame.maxX, y: builtIn.frame.minY, width: 1920, height: 1055))])
    }
    /// Clamshell: an external display and no built-in one.
    static let externalOnly = DisplayArrangement(screens: [
        .external(number: 2, frame: CGRect(x: 0, y: 0, width: 2560, height: 1440))
    ])
}

@MainActor
final class DesktopFixture {
    var id: UInt64? = 1
    /// Empty: one display, read through the active Space alone.
    var displays: [DisplayID] = []
    var displaySpaces: [DisplayID: UInt64] = [:]
}
