import Foundation

/// A display's identity: its CoreGraphics UUID string, stable across reconnects.
public struct DisplayID: Hashable, Codable, Sendable, RawRepresentable, CodingKeyRepresentable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }
}

/// The connected displays, left to right, and the one that holds spaces whose
/// anchor is not connected. Empty means one display, as before displays were modeled.
public struct DisplayList: Equatable, Sendable {
    public var ids: [DisplayID] = []
    public var fallback: DisplayID?

    public init(ids: [DisplayID] = [], fallback: DisplayID? = nil) {
        self.ids = ids
        self.fallback = fallback
    }
}
