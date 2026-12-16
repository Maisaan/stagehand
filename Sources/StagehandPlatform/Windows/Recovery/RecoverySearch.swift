import ApplicationServices

enum RecoverySearch {
    case found(AXUIElement)
    /// The window is confirmed gone from its app's window list.
    case absent
    /// Missing from the list because it is in native full screen, on a Space of its own.
    case fullScreen
    /// Missing from the list because it is on a Space the user is not on.
    case onOtherSpace
    /// The app did not answer, or window identities cannot be read at all, so
    /// absence is not established and the record must be kept.
    case unavailable

    /// Without _AXUIElementGetWindow every lookup is nil, which must not read as
    /// "every journaled window has closed".
    static var identityAvailable: Bool { AccessibilityWindowNumber.function != nil }

    /// `targetPlacement` is asked only when the window is missing from the list. A window
    /// WindowServer cannot place, or places on the current Space, stays `.absent` unless an
    /// element's number was unreadable: that element may be the window. Only WindowServer
    /// knowing no such window (`.nowhere`) still establishes absence then.
    static func match(_ elements: [AXUIElement], numbers: [CGWindowID?],
                      target: CGWindowID, identityAvailable: Bool,
                      targetPlacement: () -> NativeSpaces.Placement = { .unknown }) -> RecoverySearch {
        guard identityAvailable else { return .unavailable }
        guard let index = numbers.firstIndex(where: { $0 == target }) else {
            let everyIdentityRead = !numbers.contains(nil)
            switch targetPlacement() {
            case .fullScreen: return .fullScreen
            case .otherSpace: return .onOtherSpace
            case .nowhere: return .absent
            case .currentSpace, .unknown: return everyIdentityRead ? .absent : .unavailable
            }
        }
        return .found(elements[index])
    }
}
