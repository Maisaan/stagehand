import Foundation

public struct DisplayID: Hashable, Codable, Sendable, RawRepresentable, CodingKeyRepresentable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }
}

public struct DisplayList: Equatable, Sendable {
    public var ids: [DisplayID] = []
    public var fallback: DisplayID?

    public init(ids: [DisplayID] = [], fallback: DisplayID? = nil) {
        self.ids = ids
        self.fallback = fallback
    }
}
