import AppKit
@preconcurrency import ApplicationServices

extension WindowSystem {
    func readTitleOffMain(windowID id: String, element: AXUIElement) {
        guard titleReadsInFlight.insert(id).inserted else {
            titleRereadsPending.insert(id)
            return
        }
        let request = TitleReadRequest(element: element)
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

    private struct TitleReadRequest: @unchecked Sendable {
        let element: AXUIElement
    }
}
