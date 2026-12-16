import AppKit
import StagehandCore
import StagehandPlatform

extension StagehandModel {
    private struct SlideRun {
        let outcome: NavigationTransitionOutcome
        let focusOutcome: LayoutOutcome
        let destinationPID: Int32?
    }

    // Posting to a process is asynchronous, not an OS delivery acknowledgement.
    private static let heldInputDeliveryAllowance: Duration = .milliseconds(12)

    func runSlideTransition(_ context: LayoutContext, _ layout: LayoutPass, visibleIDs: Set<String>,
                            sliding: [WindowPlacement]) async -> LayoutOutcome? {
        let run = await slideAndFocus(context, layout, visibleIDs: visibleIDs, sliding: sliding)
        switch run.outcome {
        case .superseded:
            if let changeID = context.changeID, activeChange?.id == changeID {
                activeChange?.supersededBy = changes.first?.id
            }
            return .completed
        case .failed: return run.focusOutcome == .completed ? .interrupted : run.focusOutcome
        case .completed: break
        }
        if !context.focusAlongsideSlide, let focusedID = state.focusedWindowID,
           let outcome = await correctFocusedFrameAfterSlide(focusedID, placements: layout.placements) {
            return outcome
        }
        if context.token != nil, run.destinationPID != nil {
            try? await Task.sleep(for: Self.heldInputDeliveryAllowance)
            guard isRunning, !isSuspended, !Task.isCancelled else { return .interrupted }
        }
        return nil
    }

    private func slideAndFocus(_ context: LayoutContext, _ layout: LayoutPass, visibleIDs: Set<String>,
                               sliding: [WindowPlacement]) async -> SlideRun {
        let starts = slideStartFrames(sliding, layout)
        let targets = Dictionary(sliding.map { ($0.windowID, $0.frame) }, uniquingKeysWith: { first, _ in first })
        let token = context.token, changeID = context.changeID, request = context.request
        var slideFinished = false
        var focusOutcome = LayoutOutcome.completed
        var destinationPID = layout.destinationPID
        let translate = {
            let completed = await self.settleRibbon(
                from: starts, to: targets, visibleIDs: visibleIDs, operation: context.operation,
                snappedBeforeMotion: layout.snappedBeforeMotion, changeID: changeID
            )
            if completed {
                slideFinished = true
                self.overlays.settleDesktopCards(state: self.state)
            }
            return self.slideTranslationOutcome(settled: completed, token: token)
        }
        let focus = {
            let result = await self.focusSlideDestination(context)
            focusOutcome = result.outcome
            if let pid = result.pid { destinationPID = pid }
            return result.pid != nil
        }
        let focusConfirmed = {
            if request == .navigation { self.overlays.showNavigation(state: self.state, windows: self.windows) }
        }
        let commitInput = {
            if let token, let destinationPID { self.commitHeldInput(token: token, to: destinationPID, changeID: changeID) }
        }
        let revealBorder = { self.revealSlideBorder(in: slideFinished ? targets : starts) }
        // Motion-first navigation activates the destination only as the slide
        // ends. Raise it now so it slides in on top instead of popping forward.
        if !context.focusAlongsideSlide, let focusedID = state.focusedWindowID {
            windowSystem.raiseWithoutActivating(windowID: focusedID)
        }
        let outcome = if context.focusAlongsideSlide {
            await runConcurrentNavigation(
                revealBorderFirst: false, translate: translate, cancelTranslation: { self.ribbonMotion.cancel() },
                focus: focus, focusConfirmed: focusConfirmed, commitInput: commitInput, revealBorder: revealBorder
            )
        } else {
            await runMotionFirstNavigation(
                translate: translate, focus: focus, focusConfirmed: focusConfirmed,
                commitInput: commitInput, revealBorder: revealBorder
            )
        }
        return SlideRun(outcome: outcome, focusOutcome: focusOutcome, destinationPID: destinationPID)
    }

    // Pass 0 left every sliding window at its accepted frame, and each placeholder at its start.
    private func slideStartFrames(_ sliding: [WindowPlacement], _ layout: LayoutPass) -> [String: CGRect] {
        let placeholderStarts = focusedDisplayPlaceholderFrames
        return Dictionary(sliding.compactMap { placement in
            (layout.heldElsewhere.contains(placement.windowID)
                ? placeholderStarts[placement.windowID]
                : layout.acceptedFrames[placement.windowID] ?? MainThreadActivity.during("layout slide start read") {
                    windowSystem.frame(windowID: placement.windowID)
                })
                .map { (placement.windowID, $0) }
        }, uniquingKeysWith: { first, _ in first })
    }

    private func slideTranslationOutcome(settled: Bool, token: UInt64?) -> RibbonTranslationOutcome {
        if settled { return .readyForFocus }
        guard isRunning, !isSuspended, !Task.isCancelled else { return .failed }
        guard changes.count > 0 else { return .readyForFocus }
        guard let token else { return .superseded }
        return focusGate.cancelTransferIfEmpty(token: token) ? .superseded : .readyForFocus
    }

    private func focusSlideDestination(_ context: LayoutContext) async -> (outcome: LayoutOutcome, pid: Int32?) {
        guard let focusedID = state.focusedWindowID,
              let record = windows.first(where: { $0.id == focusedID }) else {
            return (failLayout("focus_target_missing"), nil)
        }
        let outcome = await focusManagedWindow(
            record, token: context.token, request: context.request, operation: context.operation,
            changeID: context.changeID
        )
        return (outcome, outcome == .completed ? record.pid : nil)
    }

    private func commitHeldInput(token: UInt64, to destinationPID: Int32, changeID: Int?) {
        let release = focusGate.commitTransfer(token: token, processIdentifier: destinationPID)
        stampTrace(changeID) { $0.heldInput = release }
    }

    // The border follows the frames the slide was given: the start before
    // the motion, the target once it has settled.
    private func revealSlideBorder(in frames: [String: CGRect]) {
        if let focused = state.focusedWindowID,
           let frame = frames[focused] ?? windowSystem.frame(windowID: focused) {
            updateFocusBorder(windowID: focused, frame: frame)
        } else {
            focusBorder.hide()
        }
    }

    // An app can resize its window while activating. Correct it now that
    // the motion has ended: read once, and again only after a write.
    private func correctFocusedFrameAfterSlide(_ focusedID: String,
                                               placements: [WindowPlacement]) async -> LayoutOutcome? {
        var frame = await windowSystem.framesOffMain([focusedID])[focusedID]
        guard desktopScope.refresh() == .home else {
            nativeDesktopChanged()
            return .interrupted
        }
        guard isRunning, !isSuspended, !Task.isCancelled else { return .interrupted }
        if let target = placements.first(where: { $0.windowID == focusedID })?.frame,
           let actual = frame, !framesMatch(observed: actual, target: target) {
            let written = MainThreadActivity.during("layout frame write") {
                windowSystem.setFrame(windowID: focusedID, frame: target)
            }
            frame = written ? target : MainThreadActivity.during("layout refused write readback") {
                windowSystem.frame(windowID: focusedID)
            }
        }
        if let frame {
            noteAppliedFrame(frame, windowID: focusedID)
            updateFocusBorder(windowID: focusedID, frame: frame, raiseBorder: true)
        }
        return nil
    }

    func commitInstantSwitch(_ context: LayoutContext, _ layout: LayoutPass) async -> LayoutOutcome? {
        lastTransition = Date()
        if let token = context.token, let destinationPID = layout.destinationPID {
            commitHeldInput(token: token, to: destinationPID, changeID: context.changeID)
            try? await Task.sleep(for: Self.heldInputDeliveryAllowance)
            guard isRunning, !isSuspended, !Task.isCancelled else { return .interrupted }
        }
        guard let focused = state.focusedWindowID else {
            focusBorder.hide()
            return nil
        }
        let frame = await windowSystem.framesOffMain([focused])[focused]
        guard desktopScope.refresh() == .home else {
            nativeDesktopChanged()
            return .interrupted
        }
        guard isRunning, !isSuspended, !Task.isCancelled else { return .interrupted }
        if let frame {
            updateFocusBorder(windowID: focused, frame: frame, raiseBorder: true)
        } else {
            focusBorder.hide()
        }
        return nil
    }
}
