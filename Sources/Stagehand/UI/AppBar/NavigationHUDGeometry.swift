import CoreGraphics

struct NavigationHUDGeometry {
    static let padding: CGFloat = 16
    let contentFrame: CGRect
    let attachedToNotch: Bool
    /// Navigation keeps the panel at the widest bar's frame, so a new window count, such
    /// as every switch between Spaces, only lays the bar out again inside it. Resizing the
    /// panel is a synchronous WindowServer round trip: 150-900 ms stalls under load on
    /// 2026-10-26, with a fifth of that spent in Stagehand.
    let panelFrame: CGRect

    /// The bar inside the panel, in the panel's coordinates.
    var contentInPanel: CGRect {
        contentFrame.offsetBy(dx: -panelFrame.minX, dy: -panelFrame.minY)
    }

    static func cameraHousing(screenFrame: CGRect, safeAreaTop: CGFloat,
                              auxiliaryLeft: CGRect?, auxiliaryRight: CGRect?) -> CGRect? {
        guard safeAreaTop > 0, let left = auxiliaryLeft, let right = auxiliaryRight,
              left.maxX < right.minX, left.maxX >= screenFrame.minX,
              right.minX <= screenFrame.maxX, left.height > 0, right.height > 0 else { return nil }
        return CGRect(x: left.maxX, y: screenFrame.maxY - safeAreaTop,
                      width: right.minX - left.maxX, height: safeAreaTop)
    }

    static func layout(screenFrame: CGRect, visibleFrame: CGRect, safeAreaTop: CGFloat,
                       auxiliaryLeft: CGRect?, auxiliaryRight: CGRect?, windowCount: Int,
                       warningHeight: CGFloat? = nil) -> Self {
        let notch = cameraHousing(screenFrame: screenFrame, safeAreaTop: safeAreaTop,
                                  auxiliaryLeft: auxiliaryLeft, auxiliaryRight: auxiliaryRight)
        let attached = notch != nil && warningHeight == nil
        let maximumWidth: CGFloat = warningHeight != nil ? 580 : 520
        let limit = max(1, min(maximumWidth, visibleFrame.width - 32))
        let navigationWidth = 60 + CGFloat(max(1, windowCount)) * 36
        let desiredWidth = warningHeight == nil ? navigationWidth : 580
        let height = warningHeight.map { max(72, $0) } ?? 66
        let centerX = notch?.midX ?? screenFrame.midX
        let top = attached ? (notch?.minY ?? visibleFrame.maxY) : min(visibleFrame.maxY, screenFrame.maxY - safeAreaTop) - 6
        func frame(width: CGFloat) -> CGRect {
            let left = min(max(centerX - width / 2, visibleFrame.minX + 16), visibleFrame.maxX - 16 - width)
            return CGRect(x: left, y: top - height, width: width, height: height)
        }
        let contentFrame = frame(width: min(limit, desiredWidth))
        // Centered and clamped the same way, a narrower bar lies within the widest one.
        let padded = (warningHeight == nil ? frame(width: limit) : contentFrame)
            .insetBy(dx: -padding, dy: -padding)
        return Self(contentFrame: contentFrame, attachedToNotch: attached,
                    panelFrame: CGRect(x: padded.minX, y: padded.minY, width: padded.width,
                                       height: padded.height - (attached ? padding : 0)))
    }
}
