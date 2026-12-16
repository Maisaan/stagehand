import AppKit
import StagehandCore
import StagehandPlatform

extension StagehandModel {
    /// Shortcut steps the tile check makes when every one of them applies.
    static let acceptanceTileSteps = 7

    /// Gathers the three probe windows into the active space, arranges them as one
    /// wide pane over two, checks the tile's live frames, moves focus between panes
    /// with typing during and after, swaps the bottom panes, then breaks the tile
    /// apart. Returns the steps that applied and a FAIL line for each check that
    /// did not hold.
    func acceptanceTiles(system: WindowSystem,
                         typed: inout [TypedProbe]) async -> (steps: Int, failures: [String]) {
        var failures: [String] = []
        var steps = 0
        let home = state.activeSpaceIndex
        if let away = state.spaces.indices.first(where: { $0 != home && !state.spaces[$0].windowIDs.isEmpty }) {
            navigate(.goToSpace(index: away))
            await waitUntilIdle()
            navigate(.moveToSpace(index: home, follow: true))
            await waitUntilIdle()
        }
        guard state.activeSpaceIndex == home, state.currentSpace.windowIDs.count == 3 else {
            return (0, ["FAIL: could not gather the three windows into one space for the tile check"])
        }
        /// Makes one shortcut step and checks that the tiles and focus became what
        /// the workspace predicts. A refused or ignored step counts as a failure.
        func step(_ action: NavigationAction, typeDuring index: Int? = nil) async -> Bool {
            var predicted = state
            guard predicted.apply(action) else {
                failures.append("FAIL: tile step \(action) did not apply")
                return false
            }
            navigate(action)
            if let index, let destination = predicted.focusedWindowID {
                let text = Self.probeText(index)
                await type(text)
                typed.append(TypedProbe(text: text, expectedWindowID: destination, duringTransition: true))
            }
            await waitUntilIdle()
            guard state.currentSpace.tiles.map(\.panes) == predicted.currentSpace.tiles.map(\.panes),
                  state.focusedWindowID == predicted.focusedWindowID else {
                failures.append("FAIL: tile step \(action) was refused or ended elsewhere")
                return false
            }
            steps += 1
            return true
        }
        func typeAfter(_ index: Int) async {
            guard let destination = state.focusedWindowID else { return }
            let text = Self.probeText(index)
            await type(text)
            typed.append(TypedProbe(text: text, expectedWindowID: destination, duringTransition: false))
        }
        // The first window takes the wide top pane.
        for _ in 0..<2 where state.currentSpace.focusedTileIndex.map({ $0 > 0 }) == true {
            navigate(.focusPrevious)
            await waitUntilIdle()
        }
        guard await step(.arrangeTile(.wideOverTwo), typeDuring: 4_000) else { return (steps, failures) }
        await typeAfter(4_001)
        let panes = state.currentSpace.tiles.first?.windowIDs ?? []
        let frames = panes.compactMap { system.observedFrame(windowID: $0) }
        let arranged = panes.count == 3 && frames.count == 3
            && frames[0].maxY <= min(frames[1].minY, frames[2].minY) + 1
            && abs(frames[1].minY - frames[2].minY) <= 2
            && frames[1].maxX <= frames[2].minX + 1
        if !arranged { failures.append("FAIL: the tile is not one wide pane over two side by side") }
        // Pane switches, typing right after each: down, right, up, then down again.
        for (index, action) in [NavigationAction.focusPaneBelow, .focusNext, .focusPaneAbove, .focusPaneBelow]
            .enumerated() {
            guard await step(action, typeDuring: index.isMultiple(of: 2) ? 4_010 + index : nil) else {
                return (steps, failures)
            }
            await typeAfter(4_020 + index)
        }
        // The focused bottom-left pane swaps with its right neighbor, then the tile breaks apart.
        guard await step(.moveWindowRightInTile, typeDuring: 4_030) else { return (steps, failures) }
        await typeAfter(4_031)
        _ = await step(.arrangeTile(.single))
        if state.currentSpace.tiles.count != 3 { failures.append("FAIL: the tile did not come apart into three tiles") }
        return (steps, failures)
    }
}
