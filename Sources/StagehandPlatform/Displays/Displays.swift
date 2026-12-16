import AppKit
import StagehandCore

/// A connected display. Frames are in Accessibility coordinates: y grows downward
/// from the top of the menu-bar display.
public struct Display: Equatable, Sendable {
    public let id: DisplayID
    public let number: CGDirectDisplayID
    public let frame: CGRect
    public let visibleFrame: CGRect
    public let isBuiltIn: Bool
    public let backingScaleFactor: CGFloat
    public let maximumFramesPerSecond: Int
}

/// A screen as AppKit reports it, in AppKit coordinates (y grows upward).
public struct ScreenDescription: Equatable, Sendable {
    public let id: DisplayID
    public let number: CGDirectDisplayID
    public let frame: CGRect
    public let visibleFrame: CGRect
    public let isBuiltIn: Bool
    public let backingScaleFactor: CGFloat
    public let maximumFramesPerSecond: Int

    public init(id: DisplayID, number: CGDirectDisplayID, frame: CGRect, visibleFrame: CGRect,
                isBuiltIn: Bool, backingScaleFactor: CGFloat, maximumFramesPerSecond: Int) {
        self.id = id
        self.number = number
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.isBuiltIn = isBuiltIn
        self.backingScaleFactor = backingScaleFactor
        self.maximumFramesPerSecond = maximumFramesPerSecond
    }

    @MainActor
    public init?(_ screen: NSScreen) {
        guard let number = screen.displayNumber, let id = DisplayID(displayNumber: number) else { return nil }
        self.init(id: id, number: number, frame: screen.frame, visibleFrame: screen.visibleFrame,
                  isBuiltIn: CGDisplayIsBuiltin(number) != 0, backingScaleFactor: screen.backingScaleFactor,
                  maximumFramesPerSecond: screen.maximumFramesPerSecond)
    }
}

public extension DisplayID {
    init?(displayNumber: CGDirectDisplayID) {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(displayNumber)?.takeRetainedValue(),
              let string = CFUUIDCreateString(nil, uuid) else { return nil }
        self.init(rawValue: string as String)
    }
}

public extension NSScreen {
    var displayNumber: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    @MainActor
    static func screen(displayNumber: CGDirectDisplayID) -> NSScreen? {
        screens.first { $0.displayNumber == displayNumber }
    }
}
