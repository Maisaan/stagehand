import CoreGraphics
import StagehandPlatform

/// One window's native corner radius, read again only when its identity or size changes
/// or while it is unresolved.
@MainActor
struct CachedCorner {
    enum UnresolvedRetry {
        case onRefresh
        case whenIdentified
    }

    private(set) var isCached = false
    private(set) var windowNumber: CGWindowID?
    private(set) var radius: CGFloat?
    private var isResolved = false
    private var size: CGSize?

    /// Returns whether the radius was read again.
    @discardableResult
    mutating func update(windowNumber: CGWindowID?, size: CGSize, identityChanged: Bool, refreshShape: Bool,
                         retryUnresolved: UnresolvedRetry) -> Bool {
        let retriesUnresolved = switch retryUnresolved {
        case .onRefresh: refreshShape && !isResolved
        case .whenIdentified: !isResolved && windowNumber != nil
        }
        guard identityChanged || retriesUnresolved || (refreshShape && self.size != size) else { return false }
        isCached = true
        self.windowNumber = windowNumber
        self.size = size
        if let number = windowNumber, let radius = WindowCornerRadius.cornerRadius(windowNumber: number) {
            self.radius = radius
            isResolved = true
        } else {
            if identityChanged { radius = nil }
            isResolved = false
        }
        return true
    }
}
