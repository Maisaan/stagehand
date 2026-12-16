import AppKit
@preconcurrency import ApplicationServices

struct SheetReader: Sendable {
    let accessibility: AccessibilityClient

    static func matchingSheetWindowNumber(
        pid: pid_t,
        ownerNumber: CGWindowID?,
        frame: CGRect,
        windows: [(pid: pid_t, windowNumber: CGWindowID, frame: CGRect)]
    ) -> CGWindowID? {
        guard pid > 0 else { return nil }
        let matches = windows.compactMap { window -> CGWindowID? in
            guard window.pid == pid,
                  window.windowNumber != kCGNullWindowID,
                  ownerNumber.map({ window.windowNumber != $0 }) ?? true,
                  abs(window.frame.minX - frame.minX) <= 1,
                  abs(window.frame.minY - frame.minY) <= 1,
                  abs(window.frame.width - frame.width) <= 1,
                  abs(window.frame.height - frame.height) <= 1 else {
                return nil
            }
            return window.windowNumber
        }
        return matches.count == 1 ? matches[0] : nil
    }

    func read(_ element: AXUIElement, ownerID: String, in snapshot: WindowIdentitySnapshot) -> SheetRead {
        guard let owner = snapshot.windows.first(where: { $0.id == ownerID }),
              let sheetFrame = accessibility.readFrame(element), sheetFrame.width > 1, sheetFrame.height > 1,
              let ownerFrame = accessibility.readFrame(owner.element) else {
            return SheetRead(element: element, windowNumber: nil, placement: nil, avoidsOverlay: true)
        }
        let directNumber = accessibility.windowNumber(element).flatMap { $0 == owner.number ? nil : $0 }
        let paymentPIDs = PaymentSheetGuard.paymentExtensionPIDs()
        let needsWindows = directNumber == nil || paymentPIDs?.isEmpty == false
        let visible = needsWindows ? VisibleWindowList.read(includingModalPanels: true).map {
            (pid: $0.pid, windowNumber: $0.windowNumber, frame: $0.frame)
        } : []
        let sheetWindowNumber = directNumber ?? Self.matchingSheetWindowNumber(
            pid: owner.pid,
            ownerNumber: owner.number,
            frame: sheetFrame,
            windows: visible
        )
        return SheetRead(
            element: element,
            windowNumber: sheetWindowNumber,
            placement: SheetPlacement(sheet: sheetFrame, owner: ownerFrame),
            avoidsOverlay: PaymentSheetGuard.avoidsSheetOverlay(sheetPID: AccessibilityClient.pid(of: element),
                                                                frame: sheetFrame, paymentPIDs: paymentPIDs,
                                                                windows: visible)
        )
    }
}
