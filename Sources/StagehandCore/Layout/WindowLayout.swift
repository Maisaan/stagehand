import CoreGraphics
import Foundation

public enum WindowLayout {
    public static let defaultGap: CGFloat = 8

    public static func placements(
        for state: WorkspaceState,
        availableFrame: CGRect,
        gap: CGFloat = defaultGap,
        paneGap: CGFloat = defaultGap,
        observedWidths: [String: CGFloat] = [:],
        preferredHeights: [String: CGFloat] = [:],
        observedHeights: [String: CGFloat] = [:],
        minimumWidths: [String: CGFloat] = [:],
        minimumHeights: [String: CGFloat] = [:]
    ) -> [WindowPlacement] {
        placements(for: state.currentSpace, availableFrame: availableFrame, tileGap: gap, paneGap: paneGap,
                   observedWidths: observedWidths, preferredHeights: preferredHeights,
                   observedHeights: observedHeights, minimumWidths: minimumWidths,
                   minimumHeights: minimumHeights)
    }

    public static func placements(
        for space: SpaceState,
        availableFrame: CGRect,
        tileGap: CGFloat = defaultGap,
        paneGap: CGFloat = defaultGap,
        observedWidths: [String: CGFloat] = [:],
        preferredHeights: [String: CGFloat] = [:],
        observedHeights: [String: CGFloat] = [:],
        minimumWidths: [String: CGFloat] = [:],
        minimumHeights: [String: CGFloat] = [:]
    ) -> [WindowPlacement] {
        guard !availableFrame.isEmpty, !availableFrame.isInfinite,
              availableFrame.origin.x.isFinite, availableFrame.origin.y.isFinite,
              availableFrame.width.isFinite, availableFrame.height.isFinite else { return [] }
        let gap: CGFloat = tileGap.isFinite ? tileGap : defaultGap
        let paneGap = usablePaneGap(paneGap)
        let panes = PaneMetrics(paneGap: paneGap, observedWidths: observedWidths,
                                observedHeights: observedHeights, minimumWidths: minimumWidths,
                                minimumHeights: minimumHeights)

        var cursor: CGFloat = 0
        var focusedStart: CGFloat = 0
        var focusedWidth: CGFloat = 0
        var totalWidth: CGFloat = 0
        var ribbon: [(windowID: String, frame: CGRect)] = []
        ribbon.reserveCapacity(space.windowIDs.count)
        for tile in space.tiles {
            let requestedWidth = availableFrame.width * tile.widthFraction
            var tileWidth: CGFloat = 0
            var holdsFocus = false
            if tile.windowIDs.count == 1 {
                let windowID = tile.windowIDs[0]
                let width = observedWidths[windowID]?.positiveFinite ?? requestedWidth
                let requestedHeight = preferredHeights[windowID]?.positiveFinite ?? availableFrame.height
                let height = observedHeights[windowID]?.positiveFinite ?? requestedHeight
                let frame = CGRect(x: cursor, y: availableFrame.midY - height / 2, width: width, height: height)
                holdsFocus = windowID == space.focusedWindowID
                tileWidth = width
                totalWidth = max(totalWidth, frame.maxX)
                ribbon.append((windowID: windowID, frame: frame))
            } else {
                let minimum = panes.minimumSize(of: tile.panes)
                tileWidth = min(max(requestedWidth, minimum.width), availableFrame.width)
                let tileFrame = CGRect(x: cursor, y: availableFrame.minY, width: tileWidth,
                                       height: availableFrame.height)
                let start = ribbon.count
                panes.place(tile.panes, in: tileFrame, into: &ribbon)
                for item in ribbon[start...] {
                    if item.windowID == space.focusedWindowID { holdsFocus = true }
                    totalWidth = max(totalWidth, item.frame.maxX)
                }
                totalWidth = max(totalWidth, tileFrame.maxX)
            }
            if holdsFocus {
                focusedStart = cursor
                focusedWidth = tileWidth
            }
            cursor += max(1, tileWidth + gap)
        }
        let offset: CGFloat
        if space.tiles.count == 1 {
            offset = min(0, (totalWidth - availableFrame.width) / 2)
        } else {
            let desiredOffset = gap < 0 ? focusedStart - (availableFrame.width - focusedWidth) / 2 : focusedStart
            offset = min(max(0, desiredOffset), max(0, totalWidth - availableFrame.width))
        }

        var placements: [WindowPlacement] = []
        placements.reserveCapacity(ribbon.count)
        for item in ribbon {
            let frame = item.frame.offsetBy(dx: availableFrame.minX - offset, dy: 0)
            placements.append(WindowPlacement(
                windowID: item.windowID,
                frame: frame,
                isVisible: frame.intersects(availableFrame),
                isFocused: item.windowID == space.focusedWindowID
            ))
        }
        return placements
    }

    public static func minimumTileSize(_ tile: Tile, paneGap: CGFloat, minimumWidths: [String: CGFloat],
                                       minimumHeights: [String: CGFloat]) -> CGSize {
        PaneMetrics(paneGap: usablePaneGap(paneGap), observedWidths: [:], observedHeights: [:],
                    minimumWidths: minimumWidths, minimumHeights: minimumHeights)
            .minimumSize(of: tile.panes)
    }

    private static func usablePaneGap(_ paneGap: CGFloat) -> CGFloat {
        max(0, paneGap.isFinite ? paneGap : defaultGap)
    }
}
