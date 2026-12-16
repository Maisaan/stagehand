import CoreGraphics
import Foundation

struct ParkCheck: Equatable {
    var at: TimeInterval
    var remnantWidth: CGFloat
    var displayGeneration: Int
    var bounds: CGRect?

    static let lifetime: TimeInterval = 30

    static func readReason(isParked: Bool, observationComplete: Bool, check: ParkCheck?,
                           bounds: CGRect?, remnantWidth: CGFloat,
                           displayGeneration: Int, now: TimeInterval) -> String? {
        guard isParked else { return "notParked" }
        guard observationComplete else { return "observationIncomplete" }
        guard let check else { return "noCheck" }
        guard check.displayGeneration == displayGeneration else { return "displaysChanged" }
        guard check.bounds == bounds else { return "boundsChanged" }
        guard check.remnantWidth == remnantWidth else { return "widthChanged" }
        guard now - check.at < lifetime else { return "expired" }
        return nil
    }
}
