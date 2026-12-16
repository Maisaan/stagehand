import AppKit
@preconcurrency import ApplicationServices
import os

extension WindowSystem {
    /// Moves a restored window without resizing it or requesting keyboard focus.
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
            writePosition(tracked.element, position: position)
        }
    }

    public func frame(windowID: String) -> CGRect? {
        if nativeWindows.contains(windowID: windowID) { return nativeWindows.frame(windowID: windowID) }
        guard let tracked = windows[windowID] else { return nil }
        return tracked.logicalFrame ?? readFrame(tracked.element)
    }

    /// frame(windowID:) for each window, with the Accessibility reads on a background queue,
    /// concurrently. Windows it cannot answer for are left out.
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
        guard !appReads.isEmpty else { return frames }
        let request = FrameReadRequest(system: self, elements: appReads.map(\.element))
        let readFrames = await withCheckedContinuation { (continuation: CheckedContinuation<[CGRect?], Never>) in
            Self.frameReadQueue.async {
                let results = OSAllocatedUnfairLock(initialState: [CGRect?](repeating: nil,
                                                                            count: request.elements.count))
                DispatchQueue.concurrentPerform(iterations: request.elements.count) { index in
                    let frame = request.system.readFrame(request.elements[index])
                    results.withLock { $0[index] = frame }
                }
                continuation.resume(returning: results.withLock { $0 })
            }
        }
        for (read, frame) in zip(appReads, readFrames) {
            frames[read.windowID] = frame
        }
        return frames
    }

    private struct FrameReadRequest: @unchecked Sendable {
        let system: WindowSystem
        let elements: [AXUIElement]
    }

    nonisolated private static let frameReadQueue = DispatchQueue(label: "app.stagehand.frame-read",
                                                                  qos: .userInitiated, attributes: .concurrent)

    public func isDialog(windowID: String) -> Bool {
        windows[windowID]?.isDialog == true
    }

    /// Returns the WindowServer identity captured from Accessibility discovery.
    public func windowNumber(for windowID: String) -> CGWindowID? {
        if nativeWindows.contains(windowID: windowID) { return nativeWindows.windowNumber(for: windowID) }
        return windows[windowID]?.windowNumber
    }

    /// Reads the window's current physical frame, including its parking position.
    public func observedFrame(windowID: String) -> CGRect? {
        if nativeWindows.contains(windowID: windowID) { return nativeWindows.observedFrame(windowID: windowID) }
        guard let tracked = windows[windowID] else { return nil }
        return readFrame(tracked.element)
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
            guard attribute(tracked.element, kAXMinimizedAttribute) as? Bool != true else { return false }
            var parking = tracked.parking
            let success = parking.restore(to: frame, setFrame: { requested in
                self.moveWithOwnedWindows(windowID: windowID) {
                    self.writeFrame(tracked.element, frame: requested, resizeFirst: false)
                }
            },
                                          readFrame: { self.readFrame(tracked.element) })
            windows[windowID]?.parking = parking
            return success
        }
        return moveWithOwnedWindows(windowID: windowID) {
            writeFrame(tracked.element, frame: frame)
        }
    }

    func moveWithOwnedWindows(windowID: String, move: () -> Bool) -> Bool {
        if let pid = windows[windowID]?.record.pid { motionWriter.settle(pid: pid) }
        let children = ownedWindows.filter { $0.parentID == windowID }
        guard !children.isEmpty, let parent = windows[windowID]?.element,
              let before = readPosition(parent) else { return move() }
        let childPositions = children.map { readPosition($0.element) }
        let success = move()
        guard let after = readPosition(parent) else { return success }
        for (child, childBefore) in zip(children, childPositions) {
            guard let childBefore,
                  let destination = Self.ownedWindowPosition(
                    ownerBefore: before, ownerAfter: after,
                    childBefore: childBefore, childAfter: readPosition(child.element)
                  ) else { continue }
            _ = writePosition(child.element, position: destination)
        }
        return success
    }

    static func ownedWindowPosition(
        ownerBefore: CGPoint, ownerAfter: CGPoint,
        childBefore: CGPoint, childAfter: CGPoint?
    ) -> CGPoint? {
        guard let childAfter, !samePosition(ownerBefore, ownerAfter) else { return nil }
        let destination = CGPoint(
            x: childBefore.x + ownerAfter.x - ownerBefore.x,
            y: childBefore.y + ownerAfter.y - ownerBefore.y
        )
        return samePosition(childAfter, destination) ? nil : destination
    }

    func writeFrame(_ element: AXUIElement, frame: CGRect, resizeFirst: Bool = true) -> Bool {
        frameWriteResult(element, frame: frame, resizeFirst: resizeFirst) == .matched
    }

    func frameWriteResult(_ element: AXUIElement, frame: CGRect, resizeFirst: Bool = true) -> FrameWriteResult {
        Self.frameWriteResult(frame: frame, resizeFirst: resizeFirst, readFrame: { self.readFrame(element) }, setSize: { requested in
            var size = requested
            guard let value = AXValueCreate(.cgSize, &size) else { return false }
            let pid = Self.pid(of: element)
            return MainThreadActivity.during("write size pid=\(pid)") {
                self.enhancedUserInterface.prepareForFrameWrite(pid: pid)
                return self.responsiveness.call(pid: pid, .write) {
                    AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value)
                }
            } == .success
        }, setPosition: { self.writePosition(element, position: $0) })
    }

}
