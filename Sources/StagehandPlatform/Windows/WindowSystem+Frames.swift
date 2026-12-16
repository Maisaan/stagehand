import AppKit
@preconcurrency import ApplicationServices
import os

extension WindowSystem {
    @discardableResult
    public func setPosition(windowID: String, position: CGPoint) -> Bool {
        guard position.x.isFinite, position.y.isFinite else { return false }
        if nativeWindows.contains(windowID: windowID) {
            return nativeWindows.setPosition(windowID: windowID, position: position)
        }
        guard let tracked = windows[windowID], tracked.isAdmitted,
              !tracked.parking.isParked else { return false }
        guard captureOriginalFrame(windowID: windowID) else { return false }
        return moveWithOwnedWindows(windowID: windowID) {
            accessibility.writePosition(tracked.element, position: position)
        }
    }

    public func frame(windowID: String) -> CGRect? {
        if nativeWindows.contains(windowID: windowID) { return nativeWindows.frame(windowID: windowID) }
        guard let tracked = windows[windowID] else { return nil }
        return tracked.logicalFrame ?? accessibility.readFrame(tracked.element)
    }

    public func framesOffMain(_ windowIDs: [String]) async -> [String: CGRect] {
        var frames: [String: CGRect] = [:]
        var appReads: [(windowID: String, element: AXUIElement)] = []
        for windowID in windowIDs {
            if nativeWindows.contains(windowID: windowID) {
                frames[windowID] = nativeWindows.frame(windowID: windowID)
            } else if let tracked = windows[windowID] {
                if let logicalFrame = tracked.logicalFrame {
                    frames[windowID] = logicalFrame
                } else {
                    appReads.append((windowID, tracked.element))
                }
            }
        }
        return await mergeFramesOffMain(frames, appReads: appReads)
    }

    public func observedFramesOffMain(_ windowIDs: [String]) async -> [String: CGRect] {
        var frames: [String: CGRect] = [:]
        var appReads: [(windowID: String, element: AXUIElement)] = []
        for windowID in windowIDs {
            if nativeWindows.contains(windowID: windowID) {
                frames[windowID] = nativeWindows.observedFrame(windowID: windowID)
            } else if let tracked = windows[windowID] {
                appReads.append((windowID, tracked.element))
            }
        }
        return await mergeFramesOffMain(frames, appReads: appReads)
    }

    private func mergeFramesOffMain(_ initial: [String: CGRect],
                                    appReads: [(windowID: String, element: AXUIElement)]) async -> [String: CGRect] {
        guard !appReads.isEmpty else { return initial }
        var frames = initial
        let request = FrameReadRequest(accessibility: accessibility, elements: appReads.map(\.element))
        let readFrames = await WindowQueues.result(on: WindowQueues.frameRead) { () -> [CGRect?] in
            let results = OSAllocatedUnfairLock(initialState: [CGRect?](repeating: nil,
                                                                        count: request.elements.count))
            DispatchQueue.concurrentPerform(iterations: request.elements.count) { index in
                let frame = request.accessibility.readFrame(request.elements[index])
                results.withLock { $0[index] = frame }
            }
            return results.withLock { $0 }
        }
        for (read, frame) in zip(appReads, readFrames) {
            frames[read.windowID] = frame
        }
        return frames
    }

    private struct FrameReadRequest: @unchecked Sendable {
        let accessibility: AccessibilityClient
        let elements: [AXUIElement]
    }

    public func isDialog(windowID: String) -> Bool {
        windows[windowID]?.isDialog == true
    }

    public func windowNumber(for windowID: String) -> CGWindowID? {
        if nativeWindows.contains(windowID: windowID) { return nativeWindows.windowNumber(for: windowID) }
        return windows[windowID]?.windowNumber
    }

    public func observedFrame(windowID: String) -> CGRect? {
        if nativeWindows.contains(windowID: windowID) { return nativeWindows.observedFrame(windowID: windowID) }
        guard let tracked = windows[windowID] else { return nil }
        return accessibility.readFrame(tracked.element)
    }

    @discardableResult
    public func setFrame(windowID: String, frame: CGRect) -> Bool {
        if nativeWindows.contains(windowID: windowID) { return nativeWindows.setFrame(windowID: windowID, frame: frame) }
        guard frame.origin.x.isFinite, frame.origin.y.isFinite,
              frame.width.isFinite, frame.height.isFinite,
              frame.width > 0, frame.height > 0,
              let tracked = windows[windowID] else { return false }
        guard captureOriginalFrame(windowID: windowID) else { return false }
        if tracked.parking.restoreFrame != nil {
            guard accessibility.attribute(tracked.element, kAXMinimizedAttribute) as? Bool != true else { return false }
            var parking = tracked.parking
            let success = parking.restore(to: frame, setFrame: { requested in
                self.moveWithOwnedWindows(windowID: windowID) {
                    self.accessibility.writeFrame(tracked.element, frame: requested, resizeFirst: false)
                }
            },
                                          readFrame: { self.accessibility.readFrame(tracked.element) })
            windows[windowID]?.parking = parking
            return success
        }
        return moveWithOwnedWindows(windowID: windowID) {
            accessibility.writeFrame(tracked.element, frame: frame)
        }
    }

    func moveWithOwnedWindows(windowID: String, move: () -> Bool) -> Bool {
        if let pid = windows[windowID]?.record.pid { motionWriter.settle(pid: pid) }
        let children = ownedWindows.filter { $0.parentID == windowID }
        guard !children.isEmpty, let parent = windows[windowID]?.element,
              let before = accessibility.readPosition(parent) else { return move() }
        let childPositions = children.map { accessibility.readPosition($0.element) }
        let success = move()
        guard let after = accessibility.readPosition(parent) else { return success }
        for (child, childBefore) in zip(children, childPositions) {
            guard let childBefore,
                  let destination = Self.ownedWindowPosition(
                    ownerBefore: before, ownerAfter: after,
                    childBefore: childBefore, childAfter: accessibility.readPosition(child.element)
                  ) else { continue }
            _ = accessibility.writePosition(child.element, position: destination)
        }
        return success
    }

    static func ownedWindowPosition(
        ownerBefore: CGPoint, ownerAfter: CGPoint,
        childBefore: CGPoint, childAfter: CGPoint?
    ) -> CGPoint? {
        guard let childAfter, !FrameTolerance.withinOnePoint(ownerBefore, ownerAfter) else { return nil }
        let destination = CGPoint(
            x: childBefore.x + ownerAfter.x - ownerBefore.x,
            y: childBefore.y + ownerAfter.y - ownerBefore.y
        )
        return FrameTolerance.withinOnePoint(childAfter, destination) ? nil : destination
    }

    public func centerCompanionPanel(pid: pid_t, over anchor: CGRect, within bounds: CGRect) {
        CompanionPanelPlacer(accessibility: accessibility)
            .center(pid: pid, over: anchor, within: bounds, diagnostics: focusDiagnosticsEnabled)
    }
}
