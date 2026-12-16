import Foundation

struct GestureFrameValidator: Sendable {
    struct Touch: Sendable {
        var frame: Int32
        var state: UInt32
        var x: Float
        var y: Float
        var isTouching: Bool
    }

    static let maximumTouchState: UInt32 = 7
    static let positionTolerance: Float = 0.05
    static let maximumBadFrames = 10

    private(set) var badFrames = 0
    private var lastTimestamp: Double = 0
    private var lastFrame: Int32 = 0
    var isExhausted: Bool { badFrames >= Self.maximumBadFrames }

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
