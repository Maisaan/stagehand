import AppKit
import StagehandCore
import StagehandPlatform

extension StagehandModel {
    func noteLayoutSize(windowID: String, requested: CGSize, actual: CGSize) {
        learnedMinimumWidths[windowID] = Self.learnedMinimum(learnedMinimumWidths[windowID],
                                                             requested: requested.width, actual: actual.width)
        learnedMinimumHeights[windowID] = Self.learnedMinimum(learnedMinimumHeights[windowID],
                                                              requested: requested.height, actual: actual.height)
    }

    func forgetMinimumSize(windowID: String, seen size: CGSize) {
        learnedMinimumWidths[windowID] = Self.keptMinimum(learnedMinimumWidths[windowID], seen: size.width)
        learnedMinimumHeights[windowID] = Self.keptMinimum(learnedMinimumHeights[windowID], seen: size.height)
    }

    private static func learnedMinimum(_ known: CGFloat?, requested: CGFloat, actual: CGFloat) -> CGFloat? {
        guard requested.isFinite, actual.isFinite, actual > 0 else { return known }
        return actual > requested + 1 ? max(known ?? 0, actual) : keptMinimum(known, seen: actual)
    }

    private static func keptMinimum(_ known: CGFloat?, seen: CGFloat) -> CGFloat? {
        guard let known, seen.isFinite, seen > 0, seen < known - 1 else { return known }
        return nil
    }

    func widenTilesToLearnedMinimums(holding windowIDs: [String], availableWidth: CGFloat) {
        guard availableWidth.isFinite, availableWidth > 0 else { return }
        var widened = Set<String>()
        for windowID in windowIDs {
            guard let index = state.currentSpace.tileIndex(of: windowID) else { continue }
            let tile = state.currentSpace.tiles[index]
            guard tile.isMultiPane, widened.insert(tile.id).inserted else { continue }
            let minimum = WindowLayout.minimumTileSize(tile, paneGap: paneGap, minimumWidths: learnedMinimumWidths,
                                                       minimumHeights: learnedMinimumHeights).width / availableWidth
            if minimum > tile.widthFraction {
                state.setWidthFraction(Double(minimum), for: windowID)
            }
        }
    }
}
