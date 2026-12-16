import Foundation

struct RibbonFollowMeter {
    let started: TimeInterval
    private(set) var ticks = 0
    private var lastTarget: TimeInterval?
    private var lastEntry: TimeInterval?
    private var largestTargetGap: TimeInterval?
    private var largestEntryGap: TimeInterval?
    private var droppedTicks: Int? = 0
    private var lateCallbacks = 0

    init(started: TimeInterval) {
        self.started = started
    }

    mutating func tick(target: TimeInterval, entered: TimeInterval, interval: TimeInterval?) {
        ticks += 1
        if entered > target { lateCallbacks += 1 }
        if let lastTarget {
            let gap = target - lastTarget
            largestTargetGap = max(largestTargetGap ?? 0, gap)
            if let interval, interval > 0, let dropped = droppedTicks {
                droppedTicks = dropped + max(0, Int((gap / interval).rounded()) - 1)
            } else {
                droppedTicks = nil
            }
        }
        if let lastEntry { largestEntryGap = max(largestEntryGap ?? 0, entered - lastEntry) }
        lastTarget = target
        lastEntry = entered
    }

    func summary(ended: TimeInterval, handedToAnimation: Bool) -> RibbonFollowSummary {
        RibbonFollowSummary(started: started, ended: ended, ticks: ticks, droppedTicks: droppedTicks,
                            largestTargetGap: largestTargetGap, largestCallbackGap: largestEntryGap,
                            lateCallbacks: lateCallbacks, handedToAnimation: handedToAnimation)
    }
}

struct RibbonFollowSummary: Equatable {
    let started: TimeInterval
    let ended: TimeInterval
    let ticks: Int
    let droppedTicks: Int?
    let largestTargetGap: TimeInterval?
    let largestCallbackGap: TimeInterval?
    let lateCallbacks: Int
    let handedToAnimation: Bool
}
