import AppKit
import Foundation
import StagehandCore

/// Which native Spaces a window is on, and what kind they are. Read-only private API; see
/// https://github.com/NUIKit/CGSInternal/blob/master/CGSSpace.h. Accessibility lists only
/// an app's windows on the current Space, so a window in native full screen, which macOS
/// moves to a Space of its own, or a window on a Desktop the user is not on, is missing
/// from its app's window list there.
enum NativeSpaces {
    /// CGSSpaceGetType for a Space made by native full screen. Checked on macOS 27.0.1:
    /// a full-screen 1Password window's Space reported 4, the Desktop 0.
    static let fullScreenSpaceType: Int32 = 4

    struct Space: Equatable, Sendable {
        var id: UInt64
        var type: Int32
    }

    /// Where a window missing from its app's Accessibility list is.
    enum Placement: Equatable, Sendable {
        /// Only on full-screen Spaces: macOS owns it.
        case fullScreen
        /// On a Space the user is not on: unreachable now, not gone.
        case otherSpace
        /// On the current Space, or on no Space: missing for a reason Spaces do not explain.
        case currentSpace, nowhere
        /// WindowServer did not answer.
        case unknown
    }

    private static let copySpacesForWindows = SkyLight.function(
        "CGSCopySpacesForWindows", as: (@convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?).self)
    private static let spaceType = SkyLight.function("CGSSpaceGetType", as: (@convention(c) (Int32, UInt64) -> Int32).self)
    /// kCGSAllSpacesMask: current and other Spaces.
    private static let allSpaces: Int32 = 7

    /// Every Space the window is on, or nil when WindowServer does not answer or the
    /// private symbols are missing. Empty when the window does not exist.
    static func spaces(windowNumber: UInt32) -> [Space]? {
        guard let copySpacesForWindows, let spaceType, let client = SkyLight.connection(),
              let ids = copySpacesForWindows(client, allSpaces, [NSNumber(value: windowNumber)] as CFArray)?
                  .takeRetainedValue() as? [NSNumber] else { return nil }
        return ids.map { Space(id: $0.uint64Value, type: spaceType(client, $0.uint64Value)) }
    }

    /// The Space each display shows. With one display, or with Spaces shared across
    /// displays, that is the active Space alone.
    @MainActor static func currentSpaces() -> Set<UInt64> {
        var current = Set([SkyLight.activeSpace()].compactMap { $0 })
        let displays = ManagedDisplaySpacesReader.connectedDisplays()
        if displays.count > 1, NSScreen.screensHaveSeparateSpaces,
           let displaySpace = ManagedDisplaySpacesReader.currentSpace {
            current.formUnion(displays.compactMap(displaySpace))
        }
        return current
    }

    /// Empty `currentSpaces` means WindowServer did not answer.
    static func placement(of spaces: [Space]?, currentSpaces: Set<UInt64>) -> Placement {
        guard let spaces else { return .unknown }
        guard !spaces.isEmpty else { return .nowhere }
        if spaces.allSatisfy({ $0.type == fullScreenSpaceType }) { return .fullScreen }
        guard !currentSpaces.isEmpty else { return .unknown }
        return spaces.contains { currentSpaces.contains($0.id) } ? .currentSpace : .otherSpace
    }
}

/// Each display's current native Space. With "Displays have separate Spaces" on,
/// CGSGetActiveSpace follows the display with keyboard focus, so it cannot tell a
/// Desktop switch on one display from focus moving to another.
enum ManagedDisplaySpacesReader {
    private typealias CurrentSpaceFunction = @convention(c) (Int32, CFString) -> UInt64

    private static let currentSpaceReader: (symbol: String, read: CurrentSpaceFunction)? = {
        for name in ["SLSManagedDisplayGetCurrentSpace", "CGSManagedDisplayGetCurrentSpace"] {
            if let read = SkyLight.function(name, as: CurrentSpaceFunction.self) { return (name, read) }
        }
        return nil
    }()

    /// nil when neither private symbol resolves: per-display tracking is unavailable.
    static let currentSpace: (@Sendable (DisplayID) -> UInt64?)? = {
        guard let read = currentSpaceReader?.read else { return nil }
        return { display in
            guard let client = SkyLight.connection() else { return nil }
            let id = read(client, display.rawValue as CFString)
            return id == 0 ? nil : id
        }
    }()

    static var symbol: String? { currentSpaceReader?.symbol }

    private static let copyManagedDisplaySpaces = SkyLight.function(
        "CGSCopyManagedDisplaySpaces", as: (@convention(c) (Int32) -> Unmanaged<CFArray>?).self)

    /// Every display's Spaces in Mission Control order, or nil when WindowServer does not answer.
    static func displaySpaces() -> [DisplaySpaces]? {
        guard let copyManagedDisplaySpaces, let client = SkyLight.connection(),
              let displays = copyManagedDisplaySpaces(client)?.takeRetainedValue() as? [[String: Any]] else { return nil }
        return DisplaySpaces.parse(displays)
    }

    /// For diagnostics only, keyed by WindowServer's display identifier.
    /// "Display Identifier" is the UUID, or "Main" when displays share Spaces.
    static func managedDisplaySpaces() -> [String: UInt64] {
        var spaces: [String: UInt64] = [:]
        for display in displaySpaces() ?? [] {
            if let current = display.currentSpaceID { spaces[display.identifier] = current }
        }
        return spaces
    }

    /// Online displays, asleep ones included, without the copies of a mirror set, which
    /// have no Spaces of their own.
    static func connectedDisplays() -> [DisplayID] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var numbers = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &numbers, &count) == .success else { return [] }
        return numbers.prefix(Int(count))
            .filter { CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay }
            .compactMap(DisplayID.init(displayNumber:))
    }
}

public extension DisplayID {
    /// Display UUIDs are logged by prefix only; names can carry a device owner's name.
    var logPrefix: String { String(rawValue.prefix(8)) }
}
