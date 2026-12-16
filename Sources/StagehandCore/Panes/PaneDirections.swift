public enum SplitAxis: String, Codable, Sendable {
    /// Children side by side, left to right.
    case horizontal
    /// Children top to bottom.
    case vertical
}

public enum PaneDirection: Sendable, CaseIterable {
    case left, right, up, down

    var axis: SplitAxis { self == .left || self == .right ? .horizontal : .vertical }
    var isForward: Bool { self == .right || self == .down }
}

/// The edge of a tile a joining window takes.
public enum TileEdge: Sendable {
    case left, right, top, bottom

    var axis: SplitAxis { self == .left || self == .right ? .horizontal : .vertical }
    var isLeading: Bool { self == .left || self == .top }
}
