import AppKit
import StagehandCore

/// Main-actor work that one routed event produced. The lock must not be held while
/// any of it runs, and the tap thread must not run any of it.
struct RoutingEffects: @unchecked Sendable {
    var navigationAction: NavigationAction?
    var navigationArrival: InputArrival?
    var discardedCount = 0
    var expiredToken: UInt64?
    /// A transfer begun under the lock for this event; main schedules its deadline, lets the
    /// navigation or gesture handoff adopt it, and releases it if nothing did.
    var reservedToken: UInt64?
    /// Events for already-verified destinations. Posting stays on the main actor so an
    /// injected replay sink never runs on the tap thread.
    var postings: [(event: CGEvent, pid: Int32)] = []
    var cancelledTokens: [UInt64] = []
    var isEmpty: Bool {
        navigationAction == nil && discardedCount == 0 && expiredToken == nil && reservedToken == nil
            && postings.isEmpty && cancelledTokens.isEmpty
    }
}
