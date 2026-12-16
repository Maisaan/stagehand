import Foundation

/// Typing held for a focus transfer and replayed once the destination was confirmed.
/// Counts and ages only, never key contents.
public struct HeldInputRelease: Equatable, Sendable {
    public let heldEvents: Int
    /// From the transfer's start to the commit.
    public let transferAge: TimeInterval
    /// The oldest held event's age at the commit; nil with nothing held or no readable event time.
    public let oldestHeldEventAge: TimeInterval?
    /// When the replay was posted to the destination process: posted, not received.
    public let postedUptime: TimeInterval
}
