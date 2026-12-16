import CoreGraphics
import Foundation

struct ParkCheck: Equatable {
    var at: TimeInterval
    var side: WindowParkingSide?
    var remnantWidth: CGFloat
    var displayGeneration: Int
    var bounds: CGRect?

    /// How long a parked window verified at the side is trusted without reading it again,
    /// when no notification says it moved: a backstop for apps that move windows silently.
    static let lifetime: TimeInterval = 30

    /// Why a parking request must read the window, or nil when it can skip.
    /// Each layout made up to three parking rounds, and each read the minimized state and
    /// frame of every parked window and verified it again: ~45 main-thread round trips
    /// to other apps per switch (2026-10-26 launch trace). e31ae1f added the read because
    /// a parked window can come back onscreen; its move notification now says so.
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
