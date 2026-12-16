import Foundation

public struct HeldInputRelease: Equatable, Sendable {
    public let heldEvents: Int
    public let transferAge: TimeInterval
    public let oldestHeldEventAge: TimeInterval?
    public let postedUptime: TimeInterval
}
