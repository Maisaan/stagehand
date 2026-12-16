import CoreGraphics
import Foundation

public struct Tile: Codable, Equatable, Sendable {
    public let id: String
    public private(set) var panes: PaneTree
    public internal(set) var widthFraction: Double
    public internal(set) var activeWindowID: String
    public private(set) var windowIDs: [String]

    public var isMultiPane: Bool { windowIDs.count > 1 }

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
