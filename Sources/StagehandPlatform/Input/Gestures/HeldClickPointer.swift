import AppKit

struct HeldClickPointerMove: Equatable, Sendable {
    var dx: Double
    var dy: Double
    var reanchor: Bool
}

public struct SyntheticPointerStats: Equatable, Sendable {
    public var posts = 0
    public var subPointFrames = 0
    public var reanchors = 0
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

let syntheticPointerHoldoff: TimeInterval = 0.05
let trackpadAspect = 0.62
nonisolated(unsafe) private let syntheticPointerSource: CGEventSource? = {
    let source = CGEventSource(stateID: .hidSystemState)
    source?.userData = EventMarker.syntheticPointer
    return source
}()

nonisolated(unsafe) private var syntheticAnchor = CGPoint.zero
nonisolated(unsafe) private var syntheticPosted = CGPoint.zero
nonisolated(unsafe) private var syntheticBounds = CGRect.null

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
