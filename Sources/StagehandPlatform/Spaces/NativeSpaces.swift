import AppKit
import Foundation
import StagehandCore

enum NativeSpaces {
    static let fullScreenSpaceType: Int32 = 4

    struct Space: Equatable, Sendable {
        var id: UInt64
        var type: Int32
    }

    enum Placement: Equatable, Sendable {
        case fullScreen
        case otherSpace
        case currentSpace, nowhere
        case unknown
    }

    private static let copySpacesForWindows = SkyLight.function(
        "CGSCopySpacesForWindows", as: (@convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?).self)
    private static let spaceType = SkyLight.function("CGSSpaceGetType", as: (@convention(c) (Int32, UInt64) -> Int32).self)
    private static let allSpaces: Int32 = 7

    static func spaces(windowNumber: UInt32) -> [Space]? {
        guard let copySpacesForWindows, let spaceType, let client = SkyLight.connection(),
              let ids = copySpacesForWindows(client, allSpaces, [NSNumber(value: windowNumber)] as CFArray)?
                  .takeRetainedValue() as? [NSNumber] else { return nil }
        return ids.map { Space(id: $0.uint64Value, type: spaceType(client, $0.uint64Value)) }
    }

    @MainActor static func currentSpaces() -> Set<UInt64> {
        var current = Set([SkyLight.activeSpace()].compactMap { $0 })
        let displays = ManagedDisplaySpacesReader.connectedDisplays()
        if displays.count > 1, NSScreen.screensHaveSeparateSpaces,
           let displaySpace = ManagedDisplaySpacesReader.currentSpace {
            current.formUnion(displays.compactMap(displaySpace))
        }
        return current
    }

    static func placement(of spaces: [Space]?, currentSpaces: Set<UInt64>) -> Placement {
        guard let spaces else { return .unknown }
        guard !spaces.isEmpty else { return .nowhere }
        if spaces.allSatisfy({ $0.type == fullScreenSpaceType }) { return .fullScreen }
        guard !currentSpaces.isEmpty else { return .unknown }
        return spaces.contains { currentSpaces.contains($0.id) } ? .currentSpace : .otherSpace
    }
}

enum ManagedDisplaySpacesReader {
    private typealias CurrentSpaceFunction = @convention(c) (Int32, CFString) -> UInt64

    private static let currentSpaceReader: (symbol: String, read: CurrentSpaceFunction)? = {
        for name in ["SLSManagedDisplayGetCurrentSpace", "CGSManagedDisplayGetCurrentSpace"] {
            if let read = SkyLight.function(name, as: CurrentSpaceFunction.self) { return (name, read) }
        }
        return nil
    }()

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

    static func displaySpaces() -> [DisplaySpaces]? {
        guard let copyManagedDisplaySpaces, let client = SkyLight.connection(),
              let displays = copyManagedDisplaySpaces(client)?.takeRetainedValue() as? [[String: Any]] else { return nil }
        return DisplaySpaces.parse(displays)
    }

    static func managedDisplaySpaces() -> [String: UInt64] {
        var spaces: [String: UInt64] = [:]
        for display in displaySpaces() ?? [] {
            if let current = display.currentSpaceID { spaces[display.identifier] = current }
        }
        return spaces
    }

    static func connectedDisplays() -> [DisplayID] {
        DisplayList.online()
            .filter { CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay }
            .compactMap(DisplayID.init(displayNumber:))
    }
}

public extension DisplayID {
    var logPrefix: String { String(rawValue.prefix(8)) }
}
