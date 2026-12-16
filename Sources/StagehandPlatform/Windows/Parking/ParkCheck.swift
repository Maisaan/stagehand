import CoreGraphics
import Foundation

struct ParkCheck: Equatable {
    var at: TimeInterval
    var side: WindowParkingSide?
    var remnantWidth: CGFloat
    var displayGeneration: Int
    var bounds: CGRect?

    static let lifetime: TimeInterval = 30

    static func readReason(isParked: Bool, observationComplete: Bool, check: ParkCheck?,
                           bounds: CGRect?, side: WindowParkingSide?, remnantWidth: CGFloat,
                           displayGeneration: Int, now: TimeInterval) -> String? {
        guard isParked else { return "notParked" }
        guard observationComplete else { return "observationIncomplete" }
        guard let check else { return "noCheck" }
        guard check.displayGeneration == displayGeneration else { return "displaysChanged" }
        guard check.bounds == bounds else { return "boundsChanged" }
        guard check.side == side else { return "sideChanged" }
        guard check.remnantWidth == remnantWidth else { return "widthChanged" }
        guard now - check.at < lifetime else { return "expired" }
        return nil
    }
}
