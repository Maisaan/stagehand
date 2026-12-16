import StagehandCore

struct GestureContact: Equatable, Sendable {
    var id: Int32
    var x: Double
    var y: Double
}

public enum GestureAxis: Equatable, Sendable {
    case horizontal, vertical
}

public enum GestureMode: Equatable, Sendable {
    case plain, shortcut
}

/// Displacement is in normalized trackpad coordinates, velocity in those units per second.
/// Only `ended` may commit navigation. A preview must not change keyboard focus.
public enum GestureNavigationEvent: Equatable, Sendable {
    case began(axis: GestureAxis, displacement: Double, mode: GestureMode)
    case changed(displacement: Double, velocity: Double)
    case ended(displacement: Double, velocity: Double, action: NavigationAction?, mode: GestureMode)
    case cancelled

    var endsSequence: Bool {
        switch self {
        case .ended, .cancelled: true
        case .began, .changed: false
        }
    }
}

public struct GestureNavigationCompletion: Equatable, Sendable {
    public let axis: GestureAxis
    public let displacement: Double
    public let velocity: Double
    public let recognizerAction: NavigationAction?
    public let mode: GestureMode
    public let arrival: InputArrival?
}
