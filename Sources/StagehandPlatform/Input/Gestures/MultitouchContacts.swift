import AppKit

// Private ABI reference: https://github.com/cyanyux/trident/blob/main/Sources/TridentCore/TouchModels.swift
// The runtime checks the layout before starting. Missing symbols disable gestures, not keyboard controls.
private struct RawPoint { var x: Float; var y: Float }
private struct RawVector { var position: RawPoint; var velocity: RawPoint }
private struct RawContact {
    var frame: Int32
    var timestamp: Double
    var identifier: Int32
    var state: UInt32
    var finger: Int32
    var hand: Int32
    var normalized: RawVector
    var pressure: Float
    var unused1: Int32
    var angle: Float
    var majorAxis: Float
    var minorAxis: Float
    var absolute: RawVector
    var unused2: Int32
    var unused3: Int32
    var density: Float
}

/// Layout of the private contact record, checked before any frame is read.
private let rawContactStride = 96
private let rawContactNormalizedOffset = 32
private let rawContactAbsoluteOffset = 68

func rawContactLayoutMatches() -> Bool {
    MemoryLayout<RawContact>.stride == rawContactStride
        && MemoryLayout<RawContact>.offset(of: \.normalized) == rawContactNormalizedOffset
        && MemoryLayout<RawContact>.offset(of: \.absolute) == rawContactAbsoluteOffset
}

/// MultitouchSupport reports more contacts than any trackpad has only when the frame is corrupt.
private let maximumContactsPerFrame: Int32 = 32
/// Contact states that mean a finger is on the surface: 3 is "make" (just landed), 4 is "touching".
private let touchStateMake: UInt32 = 3
private let touchStateTouching: UInt32 = 4

typealias ContactCallback = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32

let contactCallback: ContactCallback = { _, raw, count, timestamp, _ in
    guard count >= 0, count <= maximumContactsPerFrame, count == 0 || raw != nil else { return 0 }
    var contacts: [GestureContact] = []
    var touches: [GestureFrameValidator.Touch] = []
    contacts.reserveCapacity(Int(count))
    touches.reserveCapacity(Int(count))
    if let raw {
        let buffer = raw.assumingMemoryBound(to: RawContact.self)
        for index in 0..<Int(count) {
            let touch = buffer[index]
            let isTouching = touch.state == touchStateMake || touch.state == touchStateTouching
            touches.append(.init(frame: touch.frame, state: touch.state, x: touch.normalized.position.x,
                                 y: touch.normalized.position.y, isTouching: isTouching))
            if isTouching {
                contacts.append(GestureContact(id: touch.identifier, x: Double(touch.normalized.position.x), y: Double(touch.normalized.position.y)))
            }
        }
    }
    let snapshot = contacts
    let frameTouches = touches
    let flags = CGEventSource.flagsState(.combinedSessionState)
    let buttonDown = CGEventSource.buttonState(.combinedSessionState, button: .left)
    let now = ProcessInfo.processInfo.systemUptime
    let (delivery, move, dropCheck) = gestureCallbackState.withLock { state in
        (state.process(contacts: snapshot, touches: frameTouches, rawCount: count, flags: flags,
                       timestamp: timestamp, now: now, buttonDown: buttonDown),
         state.takeHeldClickPointerMove(now: now, buttonDown: buttonDown),
         state.takeDropCheck())
    }
    delivery?()
    dropCheck?()
    if let move {
        let posted = postHeldClickDrag(move)
        gestureCallbackState.withLock { $0.syntheticStats.recordPost(posted) }
    }
    return 0
}
