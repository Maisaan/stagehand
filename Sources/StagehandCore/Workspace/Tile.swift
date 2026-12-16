import CoreGraphics
import Foundation

/// One place in the ribbon: a width and a layout of panes, each holding one window.
public struct Tile: Codable, Equatable, Sendable {
    /// Stable for the tile's life in its space. A new tile takes the ID of the
    /// window that starts it, made unique within the space; it does not follow
    /// that window when it leaves.
    public let id: String
    public private(set) var panes: PaneTree
    public internal(set) var widthFraction: Double
    /// The pane that horizontal focus enters; the focused window when this tile
    /// holds focus.
    public internal(set) var activeWindowID: String
    /// Reading order, derived from `panes`. Stored because layout reads it on
    /// every gesture frame.
    public private(set) var windowIDs: [String]

    public var isMultiPane: Bool { windowIDs.count > 1 }

    /// Repairs `panes` to canonical form, keeping the first pane of a window
    /// that appears twice. A tile without panes is dropped by `SpaceState`.
    public init(
        id: String? = nil,
        panes: PaneTree,
        widthFraction: Double = SpaceState.defaultWidthFraction,
        activeWindowID: String? = nil
    ) {
        var seen = Set<String>()
        let repaired = panes.restricted { !$0.isEmpty && seen.insert($0).inserted }
        self.panes = repaired ?? Self.emptyPanes
        self.windowIDs = repaired?.windowIDs ?? []
        self.id = id.flatMap { $0.isEmpty ? nil : $0 } ?? windowIDs.first ?? ""
        self.widthFraction = SpaceState.clampedWidth(widthFraction)
        self.activeWindowID = activeWindowID.flatMap { seen.contains($0) ? $0 : nil } ?? windowIDs.first ?? ""
    }

    public init(id: String? = nil, windowID: String, widthFraction: Double = SpaceState.defaultWidthFraction) {
        self.init(id: id, panes: .pane(windowID: windowID), widthFraction: widthFraction)
    }

    private static let emptyPanes = PaneTree.split(axis: .vertical, children: [], weights: [])

    /// The window's share of the tile's width, as a fraction of the display.
    func paneWidthFraction(of windowID: String) -> Double {
        guard isMultiPane else { return widthFraction }
        let share = panes.unitFrame(of: windowID).map { Double($0.width) } ?? 1
        return SpaceState.clampedWidth(widthFraction * share)
    }

    mutating func setPanes(_ tree: PaneTree) {
        panes = tree.restricted { _ in true } ?? tree
        windowIDs = panes.windowIDs
        if !tree.contains(activeWindowID) { activeWindowID = windowIDs.first ?? "" }
    }

    mutating func swapPanes(_ first: String, _ second: String) {
        setPanes(panes.swapping(first, second))
    }

    func entryWindow(movingToward direction: PaneDirection, verticalRange: ClosedRange<CGFloat>) -> String {
        panes.entryPane(movingToward: direction, verticalRange: verticalRange, active: activeWindowID) ?? activeWindowID
    }

    /// Removes a pane of a multi-pane tile; the rest grow into its space. A
    /// removed active pane hands that role to the first pane of the sibling that
    /// absorbed its space.
    mutating func removePane(_ windowID: String) {
        guard let remaining = panes.removing(windowID) else { return }
        let successor = panes.successor(ofRemoved: windowID)
        let wasActive = windowID == activeWindowID
        setPanes(remaining)
        if wasActive, let successor { activeWindowID = successor }
    }

    private enum CodingKeys: String, CodingKey {
        case id, panes, widthFraction, activeWindowID
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try values.decodeIfPresent(String.self, forKey: .id),
            panes: try values.decodeIfPresent(PaneTree.self, forKey: .panes) ?? Self.emptyPanes,
            widthFraction: try values.decodeIfPresent(Double.self, forKey: .widthFraction)
                ?? SpaceState.defaultWidthFraction,
            activeWindowID: try values.decodeIfPresent(String.self, forKey: .activeWindowID)
        )
    }
}
