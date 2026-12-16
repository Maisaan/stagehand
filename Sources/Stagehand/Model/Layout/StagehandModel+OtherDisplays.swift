import AppKit
import StagehandCore
import StagehandPlatform

extension StagehandModel {
    /// Windows a space shown on another display has on screen; parking leaves them there.
    func windowsShownOnOtherDisplays(in arrangement: DisplayArrangement) -> Set<String> {
        Set(otherDisplayLayouts(in: arrangement).flatMap { $0.placements.filter(\.isVisible).map(\.windowID) })
    }

    struct DisplayLayout {
        let display: Display
        let spaceIndex: Int
        let placements: [WindowPlacement]
    }

    func otherDisplayLayouts(in arrangement: DisplayArrangement) -> [DisplayLayout] {
        state.displays.ids.compactMap { id in
            guard id != state.focusedDisplay, let display = arrangement.display(id),
                  let index = state.shownSpaceIndex(on: id) else { return nil }
            let placements = WindowLayout.placements(for: state.spaces[index], availableFrame: display.visibleFrame,
                                                     tileGap: gap, paneGap: paneGap,
                                                     preferredHeights: preferredHeights,
                                                     minimumWidths: learnedMinimumWidths,
                                                     minimumHeights: learnedMinimumHeights)
            return DisplayLayout(display: display, spaceIndex: index, placements: restingOffSharedEdges(
                placements, displayFrame: display.frame, sharedEdges: arrangement.sharedEdges(of: id)))
        }
    }

    /// Static frames only: no slide, no focus. A display is written again only when its
    /// layout changed; a size an app refuses is learned and applied by the next layout.
    /// A contested window is written only on its holder.
    func layoutOtherDisplays(_ layouts: [DisplayLayout], besides focusedDisplayWindowIDs: Set<String>) {
        frameMemory.otherDisplays = frameMemory.otherDisplays.filter { id, _ in layouts.contains { $0.display.id == id } }
        for (display, targets) in otherDisplayTargets(layouts, besides: focusedDisplayWindowIDs) {
            guard frameMemory.otherDisplays[display] != targets else { continue }
            for (windowID, target) in targets { writeStaticFrame(target, windowID: windowID) }
            frameMemory.otherDisplays[display] = targets
        }
    }

    func writeStaticFrame(_ target: CGRect, windowID: String) {
        if !windowSystem.isParked(windowID: windowID), let known = frameMemory.known[windowID],
           framesMatch(observed: known, target: target) { return }
        let written = windowSystem.setFrame(windowID: windowID, frame: target)
        let actual = written ? target : windowSystem.frame(windowID: windowID)
        if let actual { noteLayoutSize(windowID: windowID, requested: target.size, actual: actual.size) }
        noteAppliedFrame(actual, windowID: windowID)
    }

    /// The managed display holding most of `frame`; nil while fewer than two are managed.
    func managedDisplay(holding frame: CGRect, in arrangement: DisplayArrangement) -> DisplayID? {
        guard state.displays.ids.count > 1 else { return nil }
        let managed = arrangement.displays.filter { state.displays.ids.contains($0.id) }
        guard let holder = managed.max(by: { $0.frame.overlapArea(with: frame) < $1.frame.overlapArea(with: frame) }),
              holder.frame.overlapArea(with: frame) > 0 else { return nil }
        return holder.id
    }

    func managedDisplay(holdingWindow windowID: String) -> DisplayID? {
        guard state.displays.ids.count > 1,
              let frame = frameMemory.known[windowID] ?? windows.first(where: { $0.id == windowID })?.frame else { return nil }
        return managedDisplay(holding: frame, in: displayArrangement)
    }

    func displayOfNewWindows(_ records: [WindowRecord]) -> ((String) -> DisplayID?)? {
        guard state.displays.ids.count > 1 else { return nil }
        let arrangement = displayArrangement
        let displays = Dictionary(records.compactMap { record in
            managedDisplay(holding: record.frame, in: arrangement).map { (record.id, $0) }
        }, uniquingKeysWith: { first, _ in first })
        return { displays[$0] }
    }

    func parkingDisplay(windowID: String, in arrangement: DisplayArrangement, focused: Display) -> Display {
        guard state.displays.ids.count > 1 else { return focused }
        var candidates: [Display] = []
        for index in state.spaces.indices where state.spaces[index].windowIDs.contains(windowID) {
            guard let display = state.display(ofSpace: index).flatMap(arrangement.display),
                  !candidates.contains(where: { $0.id == display.id }) else { continue }
            candidates.append(display)
        }
        return displayToParkOn(candidates: candidates, displays: arrangement.displays,
                               currentFrame: candidates.count > 1 ? knownFrame(windowID: windowID) : nil) ?? focused
    }
}
