import AppKit

/// One frame's pointer move for a held click macOS has locked, in points.
struct HeldClickPointerMove: Equatable, Sendable {
    var dx: Double
    var dy: Double
    /// Read the cursor before moving: Stagehand's last position may no longer be its.
    var reanchor: Bool
}

/// How Stagehand's pointer moves for a held click went, for drag_and_drop_ended.
public struct SyntheticPointerStats: Equatable, Sendable {
    /// Drags posted, frames whose movement stayed under a point (kept for the next),
    /// and times the cursor had to be read again.
    public var posts = 0
    public var subPointFrames = 0
    public var reanchors = 0
    /// Since the last reset: the longest wait between frames that moved the pointer,
    /// and the slowest post.
    public var longestFrameGapMilliseconds: Double = 0
    public var slowestPostMicroseconds: Double = 0

    public init() {}

    mutating func recordPost(_ result: (posted: Bool, microseconds: Double)) {
        if result.posted {
            posts &+= 1
            slowestPostMicroseconds = max(slowestPostMicroseconds, result.microseconds)
        } else {
            subPointFrames &+= 1
        }
    }
}

/// Real drags arriving within this long stop Stagehand's own pointer moves.
let syntheticPointerHoldoff: TimeInterval = 0.05
/// Height over width of a MacBook trackpad, about 10 by 16 cm.
let trackpadAspect = 0.62
/// Marks pointer events Stagehand posts, so the input tap does not count them as real.
let syntheticPointerTag: Int64 = 0x5354_4844 // "STHD"
nonisolated(unsafe) private let syntheticPointerSource: CGEventSource? = {
    let source = CGEventSource(stateID: .hidSystemState)
    source?.userData = syntheticPointerTag
    return source
}()

// Used only on the MultitouchSupport callback thread. Where Stagehand has put the
// pointer (fractional: sub-point movement adds up), where it last posted it, and the
// displays' bounds, read again with the cursor at each reanchor.
nonisolated(unsafe) private var syntheticAnchor = CGPoint.zero
nonisolated(unsafe) private var syntheticPosted = CGPoint.zero
nonisolated(unsafe) private var syntheticBounds = CGRect.null

/// Moves the pointer, and the item a held click is carrying, by a drag Stagehand posts.
/// Called on the MultitouchSupport thread; CGEvent posting is thread-safe. The cursor
/// is read only at a reanchor: posting is asynchronous, so a read every frame could
/// return a position from before the previous post and lose that frame's movement.
/// Movement under a point is kept for the next frame instead of posted, so a resting
/// finger's jitter does not shake the cursor.
func postHeldClickDrag(_ move: HeldClickPointerMove) -> (posted: Bool, microseconds: Double) {
    if move.reanchor {
        guard let current = CGEvent(source: nil)?.location else { return (false, 0) }
        var count: UInt32 = 0
        var displays = [CGDirectDisplayID](repeating: 0, count: 8)
        guard CGGetActiveDisplayList(8, &displays, &count) == .success, count > 0 else { return (false, 0) }
        syntheticBounds = displays.prefix(Int(count)).map { CGDisplayBounds($0) }.reduce(CGRect.null) { $0.union($1) }
        syntheticAnchor = current
        syntheticPosted = current
    }
    let bounds = syntheticBounds
    let target = CGPoint(x: min(max(syntheticAnchor.x + move.dx, bounds.minX), bounds.maxX - 1),
                         y: min(max(syntheticAnchor.y + move.dy, bounds.minY), bounds.maxY - 1))
    syntheticAnchor = target
    guard abs(target.x - syntheticPosted.x) >= 1 || abs(target.y - syntheticPosted.y) >= 1 else { return (false, 0) }
    let began = DispatchTime.now().uptimeNanoseconds
    guard let event = CGEvent(mouseEventSource: syntheticPointerSource, mouseType: .leftMouseDragged,
                              mouseCursorPosition: target, mouseButton: .left) else { return (false, 0) }
    event.setIntegerValueField(.mouseEventDeltaX, value: Int64((target.x - syntheticPosted.x).rounded()))
    event.setIntegerValueField(.mouseEventDeltaY, value: Int64((target.y - syntheticPosted.y).rounded()))
    event.post(tap: .cghidEventTap)
    syntheticPosted = target
    return (true, Double(DispatchTime.now().uptimeNanoseconds - began) / 1_000)
}
