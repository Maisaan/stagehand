import AppKit
@preconcurrency import ApplicationServices

extension WindowSystem {
    func readTitleOffMain(windowID id: String, element: AXUIElement) {
        guard titleReadsInFlight.insert(id).inserted else {
            titleRereadsPending.insert(id)
            return
        }
        let request = ElementReadRequest(element: element)
        let accessibility = self.accessibility
        observationQueue(pid: AccessibilityClient.pid(of: element)).async { [weak self] in
            let title = accessibility.attribute(request.element, kAXTitleAttribute) as? String
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.applyTitleRead(title, windowID: id, element: request.element) }
            }
        }
    }

    private func applyTitleRead(_ title: String?, windowID id: String, element: AXUIElement) {
        titleReadsInFlight.remove(id)
        let reread = titleRereadsPending.remove(id) != nil
        guard started, let tracked = windows[id], tracked.isAdmitted else { return }
        if let title, title != tracked.record.title {
            windows[id]?.record = tracked.record.withTitle(title)
            MainThreadActivity.during("title change consumer") { onTitleChange?(id, title) }
        }
        if reread { readTitleOffMain(windowID: id, element: element) }
    }

    func readFrameChangeOffMain(windowID id: String, element: AXUIElement) {
        guard frameReadsInFlight.insert(id).inserted else {
            frameRereadsPending.insert(id)
            return
        }
        let request = ElementReadRequest(element: element)
        let accessibility = self.accessibility
        observationQueue(pid: AccessibilityClient.pid(of: element)).async { [weak self] in
            let frame = accessibility.readFrame(request.element)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.applyFrameChangeRead(frame, windowID: id, element: request.element) }
            }
        }
    }

    private func applyFrameChangeRead(_ frame: CGRect?, windowID id: String, element: AXUIElement) {
        frameReadsInFlight.remove(id)
        let reread = frameRereadsPending.remove(id) != nil
        guard started, let tracked = windows[id], tracked.isAdmitted,
              windowWantingFrameChanges?() == id else { return }
        if let frame {
            MainThreadActivity.during("frame change consumer") { onFrameChange?(id, frame) }
        }
        if reread { readFrameChangeOffMain(windowID: id, element: element) }
    }

    private struct ElementReadRequest: @unchecked Sendable {
        let element: AXUIElement
    }
}
