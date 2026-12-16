import Foundation

/// A tile's layout. Inner nodes split their extent along one axis by weight;
/// leaves are panes, each holding one window.
public indirect enum PaneTree: Equatable, Sendable, Codable {
    case pane(windowID: String)
    case split(axis: SplitAxis, children: [PaneTree], weights: [Double])

    static let defaultWeight = 1.0

    /// Depth first: horizontal children left to right, vertical ones top to bottom.
    public var windowIDs: [String] {
        var ids: [String] = []
        appendWindowIDs(to: &ids)
        return ids
    }

    private func appendWindowIDs(to ids: inout [String]) {
        switch self {
        case .pane(let windowID): ids.append(windowID)
        case .split(_, let children, _): for child in children { child.appendWindowIDs(to: &ids) }
        }
    }

    public func contains(_ windowID: String) -> Bool {
        switch self {
        case .pane(let id): id == windowID
        case .split(_, let children, _): children.contains { $0.contains(windowID) }
        }
    }

    public func mapWindowIDs(_ transform: (String) -> String) -> PaneTree {
        switch self {
        case .pane(let windowID): .pane(windowID: transform(windowID))
        case .split(let axis, let children, let weights):
            .split(axis: axis, children: children.map { $0.mapWindowIDs(transform) }, weights: weights)
        }
    }

    static func usableWeight(_ value: Double?) -> Double {
        guard let value, value.isFinite, value > 0 else { return defaultWeight }
        return value
    }
}
