import Foundation

/// Ready-made tile layouts. Each builds a tree from windows in reading order.
public enum PaneLayout: String, Codable, Sendable, CaseIterable {
    case single, sideBySide, stacked, grid, wideOverTwo

    public var paneCount: Int {
        switch self {
        case .single: 1
        case .sideBySide, .stacked: 2
        case .wideOverTwo: 3
        case .grid: 4
        }
    }

    /// Whether the layout has two pane columns, so its tile takes the whole width.
    var spansTwoColumns: Bool { self == .sideBySide || self == .grid || self == .wideOverTwo }

    /// Nil unless there are exactly `paneCount` windows.
    public func tree(_ windowIDs: [String]) -> PaneTree? {
        guard windowIDs.count == paneCount else { return nil }
        let panes = windowIDs.map { PaneTree.pane(windowID: $0) }
        func split(_ axis: SplitAxis, _ children: [PaneTree]) -> PaneTree {
            .split(axis: axis, children: children, weights: children.map { _ in PaneTree.defaultWeight })
        }
        return switch self {
        case .single: panes[0]
        case .sideBySide: split(.horizontal, panes)
        case .stacked: split(.vertical, panes)
        case .grid: split(.vertical, [split(.horizontal, [panes[0], panes[1]]),
                                      split(.horizontal, [panes[2], panes[3]])])
        case .wideOverTwo: split(.vertical, [panes[0], split(.horizontal, [panes[1], panes[2]])])
        }
    }
}
