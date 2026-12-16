import ApplicationServices

enum RecoverySearch {
    case found(AXUIElement)
    case absent
    case fullScreen
    case onOtherSpace
    case unavailable

    static var identityAvailable: Bool { AccessibilityWindowNumber.function != nil }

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
