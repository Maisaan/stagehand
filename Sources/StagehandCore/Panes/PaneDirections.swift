public enum SplitAxis: String, Codable, Sendable {
    case horizontal
    case vertical
}

public enum PaneDirection: Sendable, CaseIterable {
    case left, right, up, down

    var axis: SplitAxis { self == .left || self == .right ? .horizontal : .vertical }
    var isForward: Bool { self == .right || self == .down }
}

public enum TileEdge: Sendable {
    case left, right, top, bottom

    var axis: SplitAxis { self == .left || self == .right ? .horizontal : .vertical }
    var isLeading: Bool { self == .left || self == .top }
}
