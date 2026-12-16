import CoreGraphics

struct RibbonAnimationConfiguration: Equatable {
    static let `default` = Self(
        duration: 0.16,
        curve: .easeOut,
        tracking: 5,
        commitProgress: 0.3,
        flickDistance: 0.02,
        flickVelocity: 0.45,
        edgeResistance: 60,
        shortestDuration: 0.08,
        fullDurationTravel: 600
    )

    /// The settle for a move of `fullDurationTravel` points or more.
    var duration: Double
    let curve: RibbonAnimationCurve
    let tracking: Double
    let commitProgress: Double
    let flickDistance: Double
    let flickVelocity: Double
    let edgeResistance: Double
    let shortestDuration: Double
    let fullDurationTravel: CGFloat

    init(
        duration: Double,
        curve: RibbonAnimationCurve,
        tracking: Double = 5,
        commitProgress: Double = 0.3,
        flickDistance: Double = 0.02,
        flickVelocity: Double = 0.45,
        edgeResistance: Double = 60,
        shortestDuration: Double = 0.08,
        fullDurationTravel: CGFloat = 600
    ) {
        self.duration = duration
        self.curve = curve
        self.tracking = tracking
        self.commitProgress = commitProgress
        self.flickDistance = flickDistance
        self.flickVelocity = flickVelocity
        self.edgeResistance = edgeResistance
        self.shortestDuration = shortestDuration
        self.fullDurationTravel = fullDurationTravel
    }

    /// Shorter moves, like a swipe released almost home, settle sooner; the square root keeps their speed close.
    func duration(forTravel travel: CGFloat) -> Double {
        guard duration > 0 else { return 0 }
        let share = fullDurationTravel > 0 ? min(1, max(0, Double(travel / fullDurationTravel))) : 1
        return max(min(duration, shortestDuration), duration * share.squareRoot())
    }

    func duration(from: [String: CGRect], to: [String: CGRect]) -> Double {
        var travel: CGFloat = 0
        for (id, target) in to {
            guard let start = from[id] else { continue }
            travel = max(travel, abs(target.minX - start.minX))
        }
        return duration(forTravel: travel)
    }
}
