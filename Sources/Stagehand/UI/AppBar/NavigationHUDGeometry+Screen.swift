import AppKit

@MainActor
extension NavigationHUDGeometry {
    static func cameraHousing(on screen: NSScreen) -> CGRect? {
        cameraHousing(screenFrame: screen.frame, safeAreaTop: screen.safeAreaInsets.top,
                      auxiliaryLeft: screen.auxiliaryTopLeftArea, auxiliaryRight: screen.auxiliaryTopRightArea)
    }

    static func layout(on screen: NSScreen, windowCount: Int, warningHeight: CGFloat? = nil) -> Self {
        layout(screenFrame: screen.frame, visibleFrame: screen.visibleFrame,
               safeAreaTop: screen.safeAreaInsets.top,
               auxiliaryLeft: screen.auxiliaryTopLeftArea, auxiliaryRight: screen.auxiliaryTopRightArea,
               windowCount: windowCount, warningHeight: warningHeight)
    }
}
