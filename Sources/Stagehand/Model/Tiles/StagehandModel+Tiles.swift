import AppKit
import StagehandCore
import StagehandPlatform

enum TileChange: Equatable {
    case moveWindowSideways(direction: Int)
    case moveWindowVertically(direction: Int)
    case focusPane(PaneDirection)
    case arrange(PaneLayout)

    var diagnosticName: String {
        switch self {
        case .moveWindowSideways(let direction): direction < 0 ? "moveWindowLeft" : "moveWindowRight"
        case .moveWindowVertically(let direction): direction < 0 ? "moveWindowUp" : "moveWindowDown"
        case .focusPane(let direction): "focusPane.\(direction)"
        case .arrange(let layout): "arrange.\(layout.rawValue)"
        }
    }

    var actionPastTileEdge: NavigationAction? {
        switch self {
        case .focusPane(.up): .previousSpace
        case .focusPane(.down): .nextSpace
        case .moveWindowVertically(let direction): direction < 0 ? .moveWindowUpSpace : .moveWindowDownSpace
        case .focusPane, .moveWindowSideways, .arrange: nil
        }
    }

    init?(_ action: NavigationAction) {
        switch action {
        case .moveWindowLeftInTile: self = .moveWindowSideways(direction: -1)
        case .moveWindowRightInTile: self = .moveWindowSideways(direction: 1)
        case .moveWindowUpInTile: self = .moveWindowVertically(direction: -1)
        case .moveWindowDownInTile: self = .moveWindowVertically(direction: 1)
        case .focusPaneAbove: self = .focusPane(.up)
        case .focusPaneBelow: self = .focusPane(.down)
        case .arrangeTile(let layout): self = .arrange(layout)
        default: return nil
        }
    }
}

enum TileRefusal: Equatable {
    case tileDoesNotFit(windowIDs: [String], required: CGSize, available: CGSize)
    case notEnoughWindows(needed: Int, available: Int)
}

enum TileChangeOutcome: Equatable {
    case applied
    case unchanged
    case refused(TileRefusal)
}

extension StagehandModel {
    func wouldChangeState(_ action: NavigationAction) -> Bool {
        var destination = state
        if action == .focusNext || action == .focusPrevious {
            return destination.stepRibbon(by: action == .focusNext ? 1 : -1, linked: linkedRibbons)
        }
        if destination.apply(action) { return true }
        guard let pastEdge = TileChange(action)?.actionPastTileEdge else { return false }
        return destination.apply(pastEdge)
    }

    func changeTiles(_ change: TileChange, gestureID: Int? = nil) {
        guard isManaging else { return }
        if gestureAxis != nil {
            input.cancelGestureSequence()
            resetGestureTracking()
        }
        enqueue(.tiles(change), gestureID: gestureID)
    }

    func applyTileChange(_ change: TileChange) -> TileChangeOutcome {
        var candidate = state
        switch change {
        case .moveWindowSideways(let direction):
            guard candidate.moveFocusedWindowSideways(by: direction) else { return .unchanged }
        case .moveWindowVertically(let direction):
            guard candidate.moveFocusedWindowVertically(by: direction) else { return .unchanged }
        case .focusPane(let direction):
            guard candidate.focusPane(direction: direction) else { return .unchanged }
        case .arrange(let layout):
            guard let windowID = candidate.focusedWindowID else { return .unchanged }
            switch candidate.arrange(tileOf: windowID, layout: layout) {
            case .arranged: break
            case .unchanged: return .unchanged
            case .notEnoughWindows(let needed, let available):
                let refusal = TileRefusal.notEnoughWindows(needed: needed, available: available)
                reportTileRefusal(refusal, change: change, decided: "before_change")
                return .refused(refusal)
            }
        }
        if let refusal = tileRefusal(from: state, to: candidate) {
            reportTileRefusal(refusal, change: change, decided: "before_change")
            return .refused(refusal)
        }
        state = candidate
        return .applied
    }

    func tileRefusal(from previous: WorkspaceState, to next: WorkspaceState) -> TileRefusal? {
        guard let availableFrame, previous.spaces.indices.contains(next.activeSpaceIndex) else { return nil }
        let before = previous.spaces[next.activeSpaceIndex]
        for tile in next.currentSpace.tiles where tile.isMultiPane && layoutChanged(tile, since: before) {
            let required = WindowLayout.minimumTileSize(tile, paneGap: paneGap, minimumWidths: learnedMinimumWidths,
                                                        minimumHeights: learnedMinimumHeights)
            if required.width > availableFrame.width + 1 || required.height > availableFrame.height + 1 {
                return .tileDoesNotFit(windowIDs: tile.windowIDs, required: required,
                                       available: availableFrame.size)
            }
        }
        return nil
    }

    private func layoutChanged(_ tile: Tile, since before: SpaceState) -> Bool {
        guard let previous = before.tiles.first(where: { $0.id == tile.id }) else { return true }
        let members = Set(tile.windowIDs)
        return previous.panes.restricted(to: { members.contains($0) }) != tile.panes
    }

    func undoTileChangeThatDidNotFit(_ change: TileChange, stateBefore: WorkspaceState) -> Bool {
        guard let refusal = tileRefusal(from: stateBefore, to: state) else { return false }
        var restored = stateBefore
        restored.isPaused = state.isPaused
        workspaceRestoration.reconcile(state: &restored, windowIDs: windows.map(\.id),
                                       trackedWindowIDs: windowSystem.trackedWindowIDs)
        state = restored
        reportTileRefusal(refusal, change: change, decided: "after_layout")
        enqueue(.refresh)
        return true
    }

    func reportTileRefusal(_ refusal: TileRefusal, change: TileChange, decided: String) {
        var details = ["operation": "tiles.\(change.diagnosticName)", "decided": decided]
        switch refusal {
        case .tileDoesNotFit(let windowIDs, let required, let available):
            details["reason"] = "tile_does_not_fit"
            details["windowIDs"] = windowIDs.joined(separator: ",")
            details["requiredWidth"] = String(Double(required.width))
            details["requiredHeight"] = String(Double(required.height))
            details["availableWidth"] = String(Double(available.width))
            details["availableHeight"] = String(Double(available.height))
        case .notEnoughWindows(let needed, let available):
            details["reason"] = "not_enough_windows"
            details["neededWindows"] = String(needed)
            details["availableWindows"] = String(available)
        }
        diagnostics.record("tile_change_refused", details: details)
        onTileChangeRefused?(refusal)
    }

    static func message(for refusal: TileRefusal) -> String {
        switch refusal {
        case .tileDoesNotFit:
            "Not arranged: these windows can't get small enough to fit in one tile."
        case .notEnoughWindows(let needed, _):
            "Not arranged: this space needs \(needed) windows for that layout."
        }
    }

    func showTileRefusal(_ refusal: TileRefusal) {
        overlays.showNotice(Self.message(for: refusal))
    }
}
