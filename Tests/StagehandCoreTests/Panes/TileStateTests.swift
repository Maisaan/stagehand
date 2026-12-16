import CoreGraphics
import Foundation
import Testing
@testable import StagehandCore
import StagehandTestSupport

private let pool = (0..<8).map { "w\($0)" }
private let widthSamples: [Double] = [0.1, 0.25, 0.3, 0.5, 0.62, 0.75, 0.95, 1, 1.4, .nan, -2]

private func randomSpaces(_ rng: inout SeededGenerator) -> (ids: [[String]], focus: [String?], widths: [[String: Double]]) {
    var ids: [[String]] = []
    var focus: [String?] = []
    var widths: [[String: Double]] = []
    for _ in 0..<Int.random(in: 0...4, using: &rng) {
        // Duplicates and empty IDs exercise the initializer's cleanup.
        let members = (0..<Int.random(in: 0...5, using: &rng)).map { _ in
            Int.random(in: 0..<20, using: &rng) == 0 ? "" : pool.randomElement(using: &rng)!
        }
        ids.append(members)
        focus.append(Bool.random(using: &rng) ? pool.randomElement(using: &rng) : nil)
        widths.append(Dictionary(members.filter { _ in Bool.random(using: &rng) }
            .map { ($0, widthSamples.randomElement(using: &rng)!) }, uniquingKeysWith: { first, _ in first }))
    }
    return (ids, focus, widths)
}

private let displayPool = ["A", "B", "C"].map(DisplayID.init(rawValue:))

/// Up to one connected display, and anchors and shown spaces naming any display.
private func setRandomDisplays(_ state: inout WorkspaceState, _ rng: inout SeededGenerator) {
    let connected = Array(displayPool.shuffled(using: &rng).prefix(Int.random(in: 0...1, using: &rng)))
    state.setDisplays(connected, fallback: Bool.random(using: &rng) ? displayPool.randomElement(using: &rng) : nil)
}

private func makeStates(_ rng: inout SeededGenerator, withDisplays: Bool = false) -> (WorkspaceState, LegacyWorkspace) {
    let spaces = randomSpaces(&rng)
    let paused = Int.random(in: 0..<10, using: &rng) == 0
    let active = Int.random(in: -1...9, using: &rng)
    var current = WorkspaceState(isPaused: paused, spaces: spaces.ids.indices.map {
        SpaceState(windowIDs: spaces.ids[$0], focusedWindowID: spaces.focus[$0], widthFractions: spaces.widths[$0])
    }, activeSpaceIndex: active)
    if withDisplays {
        let anchored = current.spaces.map { space in
            SpaceState(tiles: space.tiles, focusedWindowID: space.focusedWindowID,
                       displayAnchor: Bool.random(using: &rng) ? displayPool.randomElement(using: &rng) : nil)
        }
        let shown = Dictionary(displayPool.filter { _ in Bool.random(using: &rng) }
            .map { ($0, Int.random(in: 0..<WorkspaceState.spaceCount, using: &rng)) }, uniquingKeysWith: { a, _ in a })
        current = WorkspaceState(isPaused: paused, spaces: anchored, activeSpaceIndex: active, shownSpaceIndices: shown)
        setRandomDisplays(&current, &rng)
    }
    let legacy = LegacyWorkspace(isPaused: paused, spaces: spaces.ids.indices.map {
        LegacySpace(windowIDs: spaces.ids[$0], focusedWindowID: spaces.focus[$0], widthFractions: spaces.widths[$0])
    }, activeSpaceIndex: active)
    return (current, legacy)
}

private let actions: [NavigationAction] = [
    .focusPrevious, .focusNext, .previousSpace, .nextSpace, .reorderPrevious, .reorderNext,
    .moveWindowUpSpace, .moveWindowDownSpace, .goToSpace(index: 0), .goToSpace(index: 2), .goToSpace(index: 8),
    .goToSpace(index: 12), .moveToSpace(index: 1, follow: true), .moveToSpace(index: 3, follow: false),
    .shareToSpace(index: 0), .shareToSpace(index: 2), .shareWindowUpSpace, .shareWindowDownSpace, .shrinkWidth, .growWidth, .nextWidthPreset,
    .previousWidthPreset, .shrinkHeight, .growHeight, .togglePause, .showSettings, .toggleShortcutHints, .toggleFileExplorer
]
private let tileActions: [NavigationAction] = [
    .focusPaneAbove, .focusPaneBelow, .moveWindowLeftInTile, .moveWindowRightInTile, .moveWindowUpInTile,
    .moveWindowDownInTile
] + PaneLayout.allCases.map { .arrangeTile($0) }
private let displayActions: [NavigationAction] = [.moveSpaceToDisplay(direction: -1), .moveSpaceToDisplay(direction: 1)]

/// Applies the same random operation to both models and returns its name and
/// whether both reported the same result.
private func applyRandomOperation(_ current: inout WorkspaceState, _ legacy: inout LegacyWorkspace,
                                  _ rng: inout SeededGenerator, withDisplays: Bool = false) -> (String, Bool) {
    let id = pool.randomElement(using: &rng)!
    let space = Int.random(in: -1...9, using: &rng)
    let other = Int.random(in: -1...9, using: &rng)
    let position = Int.random(in: -2...8, using: &rng)
    let width = widthSamples.randomElement(using: &rng)!
    switch Int.random(in: 0..<(withDisplays ? 22 : 18), using: &rng) {
    case 0:
        let live = pool.filter { _ in Int.random(in: 0..<4, using: &rng) != 0 }.shuffled(using: &rng)
        let initial = Dictionary(live.filter { _ in Bool.random(using: &rng) }
            .map { ($0, widthSamples.randomElement(using: &rng)!) }, uniquingKeysWith: { first, _ in first })
        current.reconcile(windowIDs: live, initialWidthFractions: initial)
        legacy.reconcile(windowIDs: live, initialWidthFractions: initial)
        return ("reconcile \(live) \(initial)", true)
    case 1:
        let (savedCurrent, savedLegacy) = makeStates(&rng, withDisplays: withDisplays)
        let returning = Set(pool.filter { _ in Bool.random(using: &rng) })
        current.restoreMemberships(windowIDs: returning, from: savedCurrent)
        legacy.restoreMemberships(windowIDs: returning, from: savedLegacy)
        return ("restoreMemberships \(returning.sorted()) from \(savedLegacy)", true)
    case 2:
        return ("closeEmptySpace \(space)", current.closeEmptySpace(at: space) == legacy.closeEmptySpace(at: space))
    case 3:
        return ("openSpace \(space)", current.openSpace(at: space) == legacy.openSpace(at: space))
    case 4:
        let inserted = Bool.random(using: &rng) ? id : "n\(Int.random(in: 0..<3, using: &rng))"
        return ("insert \(inserted) space \(space) at \(position) width \(width)",
                current.insert(windowID: inserted, inSpace: space, at: position, width: width)
                    == legacy.insert(windowID: inserted, inSpace: space, at: position, width: width))
    case 5:
        current.discardSpace(at: space)
        legacy.discardSpace(at: space)
        return ("discardSpace \(space)", true)
    case 6:
        return ("focus \(id)", current.focus(windowID: id) == legacy.focus(windowID: id))
    case 7:
        return ("focus \(id) space \(space)",
                current.focus(windowID: id, inSpace: space) == legacy.focus(windowID: id, inSpace: space))
    case 8:
        return ("placeAfterFocused \(id) space \(space)",
                current.placeAfterFocused(windowID: id, inSpace: space)
                    == legacy.placeAfterFocused(windowID: id, inSpace: space))
    case 9:
        return ("reorder \(id) to \(position)",
                current.reorderWindow(windowID: id, to: position) == legacy.reorderWindow(windowID: id, to: position))
    case 10:
        return ("reorder \(id) to \(position) space \(space)",
                current.reorderWindow(windowID: id, to: position, inSpace: space)
                    == legacy.reorderWindow(windowID: id, to: position, inSpace: space))
    case 11:
        return ("setWidth \(width) \(id)",
                current.setWidthFraction(width, for: id) == legacy.setWidthFraction(width, for: id))
    case 12:
        return ("removeFromCurrentSpace \(id)",
                current.removeFromCurrentSpace(windowID: id) == legacy.removeFromCurrentSpace(windowID: id))
    case 13:
        return ("remove \(id) space \(space)",
                current.remove(windowID: id, fromSpace: space) == legacy.remove(windowID: id, fromSpace: space))
    case 14:
        return ("share \(id) to \(space)",
                current.share(windowID: id, toSpace: space) == legacy.share(windowID: id, toSpace: space))
    case 15:
        return ("share \(id) \(space) to \(other)",
                current.share(windowID: id, fromSpace: space, toSpace: other)
                    == legacy.share(windowID: id, fromSpace: space, toSpace: other))
    case 16:
        return ("move \(id) \(space) to \(other)",
                current.move(windowID: id, fromSpace: space, toSpace: other)
                    == legacy.move(windowID: id, fromSpace: space, toSpace: other))
    case 18:
        setRandomDisplays(&current, &rng)
        return ("setDisplays \(current.displays)", true)
    case 19:
        let direction = [-1, 1].randomElement(using: &rng)!
        return ("focus crossing displays \(direction)",
                current.focusWindowCrossingDisplays(by: direction, visibleTiles: { _ in 0...0 })
                    == legacy.apply(direction > 0 ? .focusNext : .focusPrevious))
    case 20:
        let live = pool.filter { _ in Int.random(in: 0..<4, using: &rng) != 0 }.shuffled(using: &rng)
        let hint = displayPool.randomElement(using: &rng)!
        current.reconcile(windowIDs: live, displayOfWindow: { _ in hint })
        legacy.reconcile(windowIDs: live)
        return ("reconcile \(live) on \(hint)", true)
    case 21:
        let action = displayActions.randomElement(using: &rng)!
        return ("apply \(action)", current.apply(action) == legacy.apply(action))
    default:
        let action = actions.randomElement(using: &rng)!
        let presets = Bool.random(using: &rng) ? SpaceState.defaultWidthPresets : [0.4, .nan, 0.9, 0.4]
        // The flat model predates the one extra empty space below the last occupied one.
        if action == .nextSpace {
            var next = current
            if next.apply(action), next.currentSpace.windowIDs.isEmpty, !current.currentSpace.windowIDs.isEmpty {
                return ("empty space below", !legacy.apply(action))
            }
        }
        return ("apply \(action) presets \(presets)",
                current.apply(action, widthPresets: presets) == legacy.apply(action, widthPresets: presets))
    }
}

private func observablyEqual(_ current: WorkspaceState, _ legacy: LegacyWorkspace) -> Bool {
    guard current.isPaused == legacy.isPaused, current.activeSpaceIndex == legacy.activeSpaceIndex,
          current.displayedSpaceIndices == legacy.displayedSpaceIndices,
          current.spaces.count == legacy.spaces.count else { return false }
    return zip(current.spaces, legacy.spaces).allSatisfy { space, old in
        space.windowIDs == old.windowIDs && space.focusedWindowID == old.focusedWindowID
            && space.tiles.allSatisfy { !$0.isMultiPane }
            && old.windowIDs.allSatisfy { space.tileWidthFraction(containing: $0) == old.widthFraction(for: $0) }
    }
}

/// Canonical form: splits of two or more children with usable weights, no
/// split along its parent's axis, no empty window ID.
private func treeViolations(_ tree: PaneTree, parentAxis: SplitAxis?) -> [String] {
    switch tree {
    case .pane(let windowID):
        return windowID.isEmpty ? ["empty window ID"] : []
    case .split(let axis, let children, let weights):
        var problems: [String] = []
        if children.count < 2 { problems.append("split of \(children.count)") }
        if weights.count != children.count { problems.append("weights misaligned") }
        if !weights.allSatisfy({ $0.isFinite && $0 > 0 }) { problems.append("bad weight \(weights)") }
        if axis == parentAxis { problems.append("nested \(axis) split") }
        return problems + children.flatMap { treeViolations($0, parentAxis: axis) }
    }
}

/// The invariants every reachable state keeps.
private func invariantViolations(_ state: WorkspaceState) -> [String] {
    var problems: [String] = []
    for (index, space) in state.spaces.enumerated() {
        let flat = space.tiles.flatMap(\.windowIDs)
        if space.windowIDs != flat { problems.append("space \(index): windowIDs \(space.windowIDs) != \(flat)") }
        if Set(flat).count != flat.count { problems.append("space \(index): duplicate window") }
        if Set(space.tiles.map(\.id)).count != space.tiles.count { problems.append("space \(index): duplicate tile ID") }
        for (tileIndex, tile) in space.tiles.enumerated() {
            if tile.windowIDs.isEmpty { problems.append("space \(index): empty tile") }
            if !tile.windowIDs.contains(tile.activeWindowID) { problems.append("space \(index): active not a member") }
            if tile.windowIDs != tile.panes.windowIDs { problems.append("space \(index): stale reading order") }
            problems += treeViolations(tile.panes, parentAxis: nil).map { "space \(index) tile \(tile.id): \($0)" }
            if !(SpaceState.minimumWidthFraction...SpaceState.maximumWidthFraction).contains(tile.widthFraction) {
                problems.append("space \(index): width \(tile.widthFraction)")
            }
            for windowID in tile.windowIDs where space.tileIndex(of: windowID) != tileIndex {
                problems.append("space \(index): stale tile index for \(windowID)")
            }
        }
        if let focused = space.focusedWindowID {
            if let tile = space.tileIndex(of: focused) {
                if space.tiles[tile].activeWindowID != focused { problems.append("space \(index): focus not active") }
            } else {
                problems.append("space \(index): focus \(focused) not a member")
            }
        } else if !flat.isEmpty {
            problems.append("space \(index): occupied without focus")
        }
    }
    return problems
}

// MARK: - Singleton behavior matches the flat model

@Test func singletonTilesBehaveExactlyLikeTheFlatModel() {
    for seed in UInt64(0)..<400 {
        var rng = SeededGenerator(seed: seed)
        var (current, legacy) = makeStates(&rng)
        #expect(observablyEqual(current, legacy), "seed \(seed) initial")
        for step in 0..<40 {
            let (operation, sameResult) = applyRandomOperation(&current, &legacy, &rng)
            let equal = observablyEqual(current, legacy)
            #expect(sameResult && equal, "seed \(seed) step \(step): \(operation)\n\(current)\n\(legacy)")
            if !(sameResult && equal) { return }
        }
    }
}

@Test func withNoneOrOneDisplaySingletonTilesBehaveExactlyLikeTheFlatModel() {
    for seed in UInt64(0)..<400 {
        var rng = SeededGenerator(seed: seed)
        var (current, legacy) = makeStates(&rng, withDisplays: true)
        #expect(observablyEqual(current, legacy), "seed \(seed) initial")
        for step in 0..<40 {
            let (operation, sameResult) = applyRandomOperation(&current, &legacy, &rng, withDisplays: true)
            let equal = observablyEqual(current, legacy)
            if let only = current.displays.ids.first {
                #expect(current.spaces.indices.allSatisfy { current.display(ofSpace: $0) == only })
                #expect(current.shownSpaceIndex(on: only) == current.activeSpaceIndex)
            }
            #expect(sameResult && equal, "seed \(seed) step \(step): \(operation)\n\(current)\n\(legacy)")
            if !(sameResult && equal) { return }
        }
    }
}

@Test func singletonPlacementsMatchTheFlatLayoutExactly() {
    let frames = [
        CGRect(x: 0, y: 40, width: 1_000, height: 700),
        CGRect(x: -1_440, y: 25, width: 1_440, height: 875),
        CGRect(x: 12.5, y: 0.25, width: 333.3, height: 222.2),
        CGRect(x: 0, y: 0, width: -500, height: 300)
    ]
    let gaps: [CGFloat] = [8, 0, 30, -200, -1, .nan, .infinity]
    let sizes: [CGFloat] = [0, -1, .nan, .infinity, 1, 120, 480.5, 900, 1_600]
    for seed in UInt64(0)..<400 {
        var rng = SeededGenerator(seed: seed)
        var (state, legacy) = makeStates(&rng)
        for _ in 0..<Int.random(in: 0...6, using: &rng) { _ = applyRandomOperation(&state, &legacy, &rng) }
        let ids = state.currentSpace.windowIDs + ["stranger"]
        func randomSizes() -> [String: CGFloat] {
            Dictionary(ids.filter { _ in Bool.random(using: &rng) }.map { ($0, sizes.randomElement(using: &rng)!) },
                       uniquingKeysWith: { first, _ in first })
        }
        let frame = frames.randomElement(using: &rng)!
        let gap = gaps.randomElement(using: &rng)!
        let observedWidths = randomSizes()
        let preferredHeights = randomSizes()
        let observedHeights = randomSizes()
        // Minimums and the pane gap apply only to multi-pane tiles, so they change nothing here.
        let minimumWidths = randomSizes()
        let minimumHeights = randomSizes()
        let placements = WindowLayout.placements(
            for: state, availableFrame: frame, gap: gap, observedWidths: observedWidths,
            preferredHeights: preferredHeights, observedHeights: observedHeights,
            minimumHeights: minimumHeights
        )
        let spacePlacements = WindowLayout.placements(
            for: state.currentSpace, availableFrame: frame, tileGap: gap, paneGap: gaps.randomElement(using: &rng)!,
            observedWidths: observedWidths, preferredHeights: preferredHeights, observedHeights: observedHeights,
            minimumWidths: minimumWidths, minimumHeights: minimumHeights
        )
        let expected = LegacyWindowLayout.placements(
            for: state, availableFrame: frame, gap: gap, observedWidths: observedWidths,
            preferredHeights: preferredHeights, observedHeights: observedHeights
        )
        #expect(placements == expected, "seed \(seed)")
        #expect(spacePlacements == expected, "seed \(seed) space")
    }
}

// MARK: - Invariants

@Test func tileOperationsKeepTheInvariants() throws {
    for seed in UInt64(0)..<300 {
        var rng = SeededGenerator(seed: seed)
        var (state, legacy) = makeStates(&rng)
        for step in 0..<50 {
            let operation: String
            let id = pool.randomElement(using: &rng)!
            let space = Int.random(in: -1...9, using: &rng)
            let direction = [-2, -1, 0, 1].randomElement(using: &rng)!
            let position = Int.random(in: -1...6, using: &rng)
            let paneDirection = PaneDirection.allCases.randomElement(using: &rng)!
            let edge = [TileEdge.left, .right, .top, .bottom].randomElement(using: &rng)!
            switch Int.random(in: 0..<24, using: &rng) {
            case 0, 1:
                state.join(windowID: id, intoTileAt: position, edge: edge, inSpace: space)
                operation = "join \(id) into \(position) at \(edge) space \(space)"
            case 2:
                state.expel(windowID: id, toward: direction, inSpace: space)
                operation = "expel \(id) \(direction) space \(space)"
            case 3:
                state.expel(windowID: id, toTileAt: position, inSpace: space)
                operation = "expel \(id) to \(position) space \(space)"
            case 4:
                let action = tileActions.randomElement(using: &rng)!
                state.apply(action)
                operation = "apply \(action)"
            case 5, 6:
                state.moveFocusedWindowSideways(by: direction)
                operation = "sideways \(direction)"
            case 7:
                state.moveFocusedWindowVertically(by: direction)
                operation = "vertically \(direction)"
            case 8, 9:
                state.focusPane(direction: paneDirection)
                operation = "focusPane \(paneDirection)"
            case 10, 11:
                state.swapPane(windowID: id, direction: paneDirection, inSpace: space)
                operation = "swapPane \(id) \(paneDirection) space \(space)"
            case 12:
                let point = CGPoint(x: Double.random(in: 0...1, using: &rng), y: Double.random(in: 0...1, using: &rng))
                state.movePane(windowID: id, to: point, inSpace: space)
                operation = "movePane \(id) \(point) space \(space)"
            case 13, 14:
                let layout = PaneLayout.allCases.randomElement(using: &rng)!
                state.arrange(tileOf: id, layout: layout)
                operation = "arrange \(id) \(layout)"
            case 15:
                let neighbor = pool.randomElement(using: &rng)!
                let fraction = [0.1, 0.5, 0.9, 0, 1, .nan].randomElement(using: &rng)!
                state.setSplitShares(windowID: id, neighborID: neighbor, fraction: fraction)
                operation = "shares \(id) \(neighbor) \(fraction)"
            case 16:
                let returning = "n\(Int.random(in: 0..<3, using: &rng))"
                let saved = Tile(panes: .h(.p("w1"), .v(.p(returning), .p("w4"), weights: [2, 1]), .p("w6")))
                state.rejoin(windowID: returning, savedTile: saved, inSpace: space)
                operation = "rejoin \(returning) space \(space)"
            default:
                operation = applyRandomOperation(&state, &legacy, &rng).0
            }
            let problems = invariantViolations(state)
            #expect(problems.isEmpty, "seed \(seed) step \(step) \(operation): \(problems)\n\(state)")
            let decoded = try JSONDecoder().decode(WorkspaceState.self, from: JSONEncoder().encode(state))
            #expect(decoded == state, "seed \(seed) step \(step) \(operation): round trip")
            let placements = WindowLayout.placements(for: state, availableFrame: CGRect(x: 0, y: 0, width: 1_000, height: 700))
            #expect(placements.map(\.windowID) == state.currentSpace.windowIDs)
            #expect(placements.filter(\.isFocused).map(\.windowID) == state.focusedWindowID.map { [$0] } ?? [])
            if !problems.isEmpty || decoded != state { return }
        }
    }
}
