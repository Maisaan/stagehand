import AppKit
import StagehandCore
import StagehandPlatform

/// The change queue and the layout, focus, parking, and ribbon motion of each change.
extension StagehandModel {
    func failLayout(_ reason: String, details: [String: String] = [:]) -> LayoutOutcome {
        var context = workspaceDetails()
        context["reason"] = reason
        context.merge(details) { _, new in new }
        diagnostics.record("layout_failed", details: context)
        return .failed(reason: reason)
    }

    func applyLayout(token: UInt64?, request: LayoutRequestPolicy, operation: String,
                             slideFrom: [String: CGRect]? = nil,
                             focusAlongsideSlide: Bool = false) async -> LayoutOutcome {
        let layoutStart = ContinuousClock.now
        // Read before any await: work that outlives the change keeps its own ID.
        let changeID = activeChange?.id
        guard desktopScope.refresh() == .home else {
            nativeDesktopChanged()
            return .interrupted
        }
        let arrangement = displayArrangement
        guard let display = focusedDisplay(in: arrangement) else {
            if let token { focusGate.cancelTransfer(token: token) }
            return failLayout("display_frame_unavailable")
        }
        let context = LayoutContext(
            token: token, request: request, operation: operation, slideFrom: slideFrom,
            focusAlongsideSlide: focusAlongsideSlide, changeID: changeID, layoutStart: layoutStart,
            arrangement: arrangement, display: display, availableFrame: display.visibleFrame,
            sharedEdges: arrangement.sharedEdges(of: display.id)
        )
        // Native frame setters and focus confirmation are separate operations. Never
        // leave the old outline on screen or follow their intermediate notifications.
        isLayingOutWindows = true
        overlays.updateBorder(frame: .zero, visible: false)
        defer { isLayingOutWindows = false }
        var layout = LayoutPass()
        captureMissingPreferredHeights()
        if let outcome = await runLayoutPasses(context, &layout) { return outcome }
        return await finishLayout(context, layout)
    }

    // Capture a new window's preferred height before the first managed size write.
    // Accepted constraints belong to this layout pass, not the saved preference.
    private func captureMissingPreferredHeights() {
        let knownIDs = Set(windows.map(\.id))
        preferredHeights = preferredHeights.filter { knownIDs.contains($0.key) }
        for window in windows where preferredHeights[window.id] == nil {
            preferredHeights[window.id] = MainThreadActivity.during("layout preferred height read") {
                windowSystem.frame(windowID: window.id)?.height
            } ?? window.frame.height
        }
        if !learnedMinimumWidths.isEmpty {
            learnedMinimumWidths = learnedMinimumWidths.filter { knownIDs.contains($0.key) }
        }
        if !learnedMinimumHeights.isEmpty {
            learnedMinimumHeights = learnedMinimumHeights.filter { knownIDs.contains($0.key) }
        }
    }

    private func finishLayout(_ context: LayoutContext, _ layout: LayoutPass) async -> LayoutOutcome {
        let visibleIDs = Set(layout.placements.filter(\.isVisible).map(\.windowID)).subtracting(layout.heldElsewhere)
        let sliding = layout.placements.filter {
            $0.isVisible || context.slideFrom?[$0.windowID]?.intersects(context.availableFrame) == true
        }
        let animatedWindowIDs = context.slideFrom == nil ? Set<String>() : Set(sliding.map(\.windowID))
        guard preferenceFocusStillMatches(context.request) else { return .completed }
        guard desktopScope.refresh() == .home else {
            nativeDesktopChanged()
            return .interrupted
        }
        let placementFrames = Dictionary(layout.placements.map { ($0.windowID, $0.frame) },
                                         uniquingKeysWith: { first, _ in first })
        if let outcome = await parkWindowsOutsideLayout(keeping: visibleIDs.union(animatedWindowIDs),
                                                        layoutFrames: placementFrames) {
            return outcome
        }
        guard preferenceFocusStillMatches(context.request) else { return .completed }
        preferencesNeedLayout = false
        // The destination is known now; focus is confirmed only after the slide.
        if context.request == .navigation { overlays.showNavigation(state: state, windows: windows) }
        if context.slideFrom != nil {
            if let outcome = await runSlideTransition(context, layout, visibleIDs: visibleIDs, sliding: sliding) {
                return outcome
            }
        } else if let outcome = await commitInstantSwitch(context, layout) {
            return outcome
        }
        finishOtherDisplays(context, layout, visibleIDs: visibleIDs)
        return .completed
    }

    func parkWindowsOutsideLayout(keeping keptIDs: Set<String>,
                                  layoutFrames: [String: CGRect]) async -> LayoutOutcome? {
        switch await parkHiddenWindows(keeping: keptIDs, layoutFrames: layoutFrames) {
        case .interrupted: return .interrupted
        case .failed(let details): return failLayout("window_parking_failed", details: details)
        case .completed: return nil
        }
    }

    private func finishOtherDisplays(_ context: LayoutContext, _ layout: LayoutPass, visibleIDs: Set<String>) {
        let otherLayouts = otherDisplayLayouts(in: context.arrangement)
        layoutOtherDisplays(otherLayouts, besides: visibleIDs)
        settleContestedPlaceholders(on: context.display, placements: layout.placements,
                                    heldElsewhere: layout.heldElsewhere, otherLayouts: otherLayouts)
        overlays.setBorderColor(focusBorderColor)
        if context.request == .navigation { overlays.showNavigation(state: state, windows: windows) }
        else { overlays.updateNavigation(state: state, windows: windows) }
        overlays.settleDesktopCards(state: state)
    }

    /// Records a frame a layout wrote and verified, or accepted as matching.
    func noteAppliedFrame(_ frame: CGRect?, windowID: String) {
        lastAppliedFrames[windowID] = frame
        if let frame { knownFrames[windowID] = frame }
    }

    /// The frame Stagehand last wrote or scanned; a parked window's logical frame.
    /// Reads from the app only for a window it has never placed or scanned.
    func knownFrame(windowID: String) -> CGRect? {
        if windowSystem.isParked(windowID: windowID) { return windowSystem.frame(windowID: windowID) }
        return knownFrames[windowID] ?? windowSystem.frame(windowID: windowID)
    }

    func navigationFrames() -> [String: CGRect] {
        let arrangement = displayArrangement
        guard let display = focusedDisplay(in: arrangement) else { return [:] }
        let members = Set(state.currentSpace.windowIDs)
        let actual = Dictionary(windows.filter { members.contains($0.id) }.compactMap { window in
            knownFrame(windowID: window.id).map { (window.id, $0) }
        }, uniquingKeysWith: { first, _ in first })
        let placements = restingOffSharedEdges(
            WindowLayout.placements(for: state.currentSpace, availableFrame: display.visibleFrame,
                                    tileGap: gap, paneGap: paneGap,
                                    observedWidths: actual.mapValues(\.width),
                                    observedHeights: actual.mapValues(\.height)),
            displayFrame: display.frame, sharedEdges: arrangement.sharedEdges(of: display.id))
        let shownAsPlaceholders = focusedDisplayPlaceholderFrames
        var frames = Dictionary(placements.map {
            ($0.windowID, $0.isVisible ? shownAsPlaceholders[$0.windowID] ?? actual[$0.windowID] ?? $0.frame : $0.frame)
        }, uniquingKeysWith: { first, _ in first })
        if ribbonMotion.isRunning { frames.merge(ribbonMotion.frames) { _, moving in moving } }
        if let presentationFrames { frames.merge(presentationFrames) { _, moving in moving } }
        return frames
    }

}
