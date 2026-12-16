import AppKit
import StagehandCore
import StagehandPlatform

extension StagehandModel {
    func manageOwnWindow(_ window: NSWindow) {
        _ = windowSystem.registerOwnWindow(window: window)
        if isRunning && !isSuspended { scheduleRefresh() }
    }

    func actualWidthPercent(for window: WindowRecord) -> Int? {
        guard isRunning, let availableFrame, availableFrame.width > 0 else { return nil }
        return Int((window.frame.width / availableFrame.width * 100).rounded())
    }

    /// Keys alone cross displays at a ribbon's end (owner decision 5); swipes never do.
    func navigateFromKeyboard(_ action: NavigationAction) {
        navigate(action, crossingDisplays: action == .focusNext || action == .focusPrevious)
    }

    func navigate(_ action: NavigationAction, gestureID: Int? = nil,
                  crossingDisplays: Bool = false) {
        switch action {
        case .showSettings: showSettings?()
        case .togglePause: isRunning ? pause() : start()
        case .toggleShortcutHints: overlays.toggleShortcutHints()
        case .toggleFileExplorer:
            guard isRunning, !isSuspended, !isRecordingShortcut, !pointer.isButtonDown,
                  desktopScope.refresh() == .home else { return }
            overlays.toggleFileExplorer(requiresNotchHover: fileExplorerRequiresNotchHover)
        default:
            // Tile changes go through the tile change queue, which refuses a tile
            // that would not fit instead of pausing.
            if let tileChange = TileChange(action) {
                changeTiles(tileChange, gestureID: gestureID)
                return
            }
            guard isRunning, !isSuspended else { return }
            if gestureAxis != nil {
                input.cancelGestureSequence()
                resetGestureTracking()
            }
            enqueue(.action(action), gestureID: gestureID,
                    crossingDisplays: crossingDisplays)
        }
    }

    func removeMembership(windowID: String) {
        guard isRunning, !isSuspended else { return }
        enqueue(.remove(windowID))
    }

    func shareMembership(windowID: String, spaceIndex: Int) {
        guard isRunning, !isSuspended else { return }
        enqueue(.share(windowID: windowID, spaceIndex: spaceIndex))
    }

    func focusWindow(_ id: String) {
        guard isRunning, !isSuspended else { return }
        enqueue(.focus(id))
    }

    func moveMembership(windowID: String, fromSpaceIndex: Int, toSpaceIndex: Int) {
        guard isRunning, !isSuspended else { return }
        enqueue(.moveMembership(windowID: windowID, fromSpaceIndex: fromSpaceIndex,
                                toSpaceIndex: toSpaceIndex))
    }

    func shareMembership(windowID: String, fromSpaceIndex: Int, toSpaceIndex: Int) {
        guard isRunning, !isSuspended else { return }
        enqueue(.shareMembership(windowID: windowID, fromSpaceIndex: fromSpaceIndex,
                                 toSpaceIndex: toSpaceIndex))
    }

    func removeMembership(windowID: String, fromSpaceIndex: Int) {
        guard isRunning, !isSuspended else { return }
        enqueue(.removeMembership(windowID: windowID, fromSpaceIndex: fromSpaceIndex))
    }

    func reorderWindow(windowID: String, toIndex: Int, spaceIndex: Int) {
        guard isRunning, !isSuspended else { return }
        enqueue(.reorderWindow(windowID: windowID, toIndex: toIndex, spaceIndex: spaceIndex))
    }

    func focusWindow(_ id: String, inSpace spaceIndex: Int) {
        guard isRunning, !isSuspended else { return }
        enqueue(.focusInSpace(windowID: id, spaceIndex: spaceIndex))
    }

    func adjustFocusedWindowHeight(growing: Bool) -> Bool {
        guard let windowID = state.focusedWindowID,
              let availableFrame else { return false }
        // The height shortcuts set a lone window's preferred height. A pane's
        // height is its share of the tile; changing the preference there would
        // only change the height it takes when it is alone again.
        if let tile = state.currentSpace.tileIndex(of: windowID),
           state.currentSpace.tiles[tile].isMultiPane { return false }
        let currentHeight = windowSystem.frame(windowID: windowID)?.height
            ?? preferredHeights[windowID]
            ?? availableFrame.height
        guard let height = adjustedWindowHeight(
            current: currentHeight,
            available: availableFrame.height,
            growing: growing
        ) else { return false }
        preferredHeights[windowID] = height
        return true
    }
}
