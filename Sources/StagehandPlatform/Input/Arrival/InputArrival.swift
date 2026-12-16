import Foundation

public struct InputArrival: Equatable, Sendable {
    public enum Source: String, Sendable {
        case keyboardTap
        case trackpad
        case hotKeyCallback
    }

    public let source: Source
    public let eventUptime: TimeInterval?
    public let receivedUptime: TimeInterval
    public internal(set) var deliveredUptime: TimeInterval?
    public let touchesLandedUptime: TimeInterval?

    public init(source: Source, eventUptime: TimeInterval?, receivedUptime: TimeInterval,
                deliveredUptime: TimeInterval? = nil, touchesLandedUptime: TimeInterval? = nil) {
        self.source = source
        self.eventUptime = eventUptime
        self.receivedUptime = receivedUptime
        self.deliveredUptime = deliveredUptime
        self.touchesLandedUptime = touchesLandedUptime
    }

    @MainActor public private(set) static var beingDelivered: InputArrival?

    @MainActor public static func delivering(_ arrival: InputArrival?, _ handler: () -> Void) {
        let outer = beingDelivered
        var delivered = arrival
        if delivered?.deliveredUptime == nil { delivered?.deliveredUptime = ProcessInfo.processInfo.systemUptime }
        beingDelivered = delivered
        defer { beingDelivered = outer }
        handler()
    }
}
