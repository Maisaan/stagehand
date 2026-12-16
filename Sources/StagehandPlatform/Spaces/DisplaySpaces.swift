import AppKit

/// One display's Spaces in Mission Control order, as WindowServer lists them.
public struct DisplaySpaces: Equatable, Sendable {
    public struct Space: Equatable, Sendable {
        public var id: UInt64
        public var isDesktop: Bool

        public init(id: UInt64, isDesktop: Bool) {
            self.id = id
            self.isDesktop = isDesktop
        }
    }

    /// The display's UUID, or "Main" when displays share Spaces.
    public var identifier: String
    public var currentSpaceID: UInt64?
    public var spaces: [Space]

    public init(identifier: String, currentSpaceID: UInt64?, spaces: [Space]) {
        self.identifier = identifier
        self.currentSpaceID = currentSpaceID
        self.spaces = spaces
    }

    /// CGSSpaceGetType's value for an ordinary Desktop.
    private static let desktopType = 0

    static func parse(_ displays: [[String: Any]]) -> [DisplaySpaces] {
        displays.compactMap { display in
            guard let identifier = display["Display Identifier"] as? String else { return nil }
            let current = (display["Current Space"] as? [String: Any])?["ManagedSpaceID"] as? NSNumber
            let spaces = (display["Spaces"] as? [[String: Any]] ?? []).compactMap { space -> Space? in
                guard let id = space["ManagedSpaceID"] as? NSNumber else { return nil }
                return Space(id: id.uint64Value, isDesktop: (space["type"] as? NSNumber)?.intValue == desktopType)
            }
            return DisplaySpaces(identifier: identifier, currentSpaceID: current?.uint64Value, spaces: spaces)
        }
    }

    public static func current() -> [DisplaySpaces]? { ManagedDisplaySpacesReader.displaySpaces() }

    public static func identifier(of display: CGDirectDisplayID) -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String?
    }
}
