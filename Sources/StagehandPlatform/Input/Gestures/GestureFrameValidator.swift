import Foundation

/// Rejects contact frames that cannot have come from a working trackpad. The private
/// framework has no contract; after a macOS update it may report garbage with the right
/// struct size, and the recognizer must not act on it.
struct GestureFrameValidator: Sendable {
    struct Touch: Sendable {
        var frame: Int32
        var state: UInt32
        var x: Float
        var y: Float
        var isTouching: Bool
    }

    /// MultitouchSupport states run 0 (not tracking) through 7 (out of range).
    static let maximumTouchState: UInt32 = 7
    /// Positions are normalized 0...1; a small tolerance absorbs edge rounding.
    static let positionTolerance: Float = 0.05
    /// Consecutive corrupt frames before gestures turn themselves off.
    static let maximumBadFrames = 10

    private(set) var badFrames = 0
    private var lastTimestamp: Double = 0
    private var lastFrame: Int32 = 0
    var isExhausted: Bool { badFrames >= Self.maximumBadFrames }

    /// Returns false when the frame must be ignored. A rejected frame also resets the
    /// baseline so one clock reset counts once rather than failing every later frame.
    mutating func accept(timestamp: Double, touches: [Touch]) -> Bool {
        let range = -Self.positionTolerance...(1 + Self.positionTolerance)
        let valid = timestamp.isFinite && timestamp >= lastTimestamp && touches.allSatisfy { touch in
            touch.state <= Self.maximumTouchState && touch.frame >= lastFrame
                && (!touch.isTouching || (touch.x.isFinite && touch.y.isFinite && range.contains(touch.x) && range.contains(touch.y)))
        }
        lastTimestamp = timestamp.isFinite ? timestamp : 0
        lastFrame = touches.map(\.frame).max() ?? lastFrame
        if valid {
            badFrames = 0
        } else {
            badFrames += 1
        }
        return valid
    }
}
