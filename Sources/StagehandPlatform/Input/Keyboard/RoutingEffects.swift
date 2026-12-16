import AppKit
import StagehandCore

struct RoutingEffects: @unchecked Sendable {
    var navigationAction: NavigationAction?
    var navigationArrival: InputArrival?
    var discardedCount = 0
    var expiredToken: UInt64?
    var reservedToken: UInt64?
    var postings: [(event: CGEvent, pid: Int32)] = []
    var cancelledTokens: [UInt64] = []
    var isEmpty: Bool {
        navigationAction == nil && discardedCount == 0 && expiredToken == nil && reservedToken == nil
            && postings.isEmpty && cancelledTokens.isEmpty
    }
}
