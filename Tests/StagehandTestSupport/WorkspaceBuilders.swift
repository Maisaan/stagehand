import CoreGraphics
import StagehandCore

extension SpaceState {
    public static func lone(_ windowIDs: [String], focused: String? = nil, anchor: DisplayID? = nil,
                            widthFraction: Double = SpaceState.defaultWidthFraction) -> SpaceState {
        SpaceState(tiles: windowIDs.map { Tile(windowID: $0, widthFraction: widthFraction) },
                   focusedWindowID: focused ?? windowIDs.first, displayAnchor: anchor)
    }

    public static func stacked(_ tiles: [[String]], focus: String? = nil, widths: [Double]? = nil,
                               weights: [[Double]]? = nil) -> SpaceState {
        SpaceState(tiles: tiles.enumerated().map { index, members in
            Tile(stacking: members, widthFraction: widths?[index] ?? SpaceState.defaultWidthFraction,
                 weights: weights?[index] ?? [])
        }, focusedWindowID: focus)
    }
}

extension WorkspaceState {
    public static func stacked(_ tiles: [[String]], focus: String? = nil, widths: [Double]? = nil,
                               weights: [[Double]]? = nil) -> WorkspaceState {
        WorkspaceState(spaces: [.stacked(tiles, focus: focus, widths: widths, weights: weights)])
    }

    public var currentTileWindowIDs: [[String]] { currentSpace.tiles.map(\.windowIDs) }
}

extension Array where Element == WindowPlacement {
    public func frame(of windowID: String) -> CGRect? {
        first { $0.windowID == windowID }?.frame
    }
}
