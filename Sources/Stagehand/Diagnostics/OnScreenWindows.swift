import CoreGraphics

struct OnScreenWindow {
    let ownerPID: pid_t?
    let layer: Int?
    let number: Int?
}

func onScreenWindowsFrontToBack() -> [OnScreenWindow] {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        as? [[String: Any]] ?? []
    return list.map {
        OnScreenWindow(ownerPID: $0[kCGWindowOwnerPID as String] as? pid_t,
                       layer: $0[kCGWindowLayer as String] as? Int,
                       number: $0[kCGWindowNumber as String] as? Int)
    }
}
