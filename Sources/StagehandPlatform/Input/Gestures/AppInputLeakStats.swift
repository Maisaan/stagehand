import Foundation

struct AppInputLeakStats: Equatable, Sendable {
    struct Counts: Equatable, Sendable {
        var scroll = 0
        var gesture = 0
        var summary: String { "\(scroll)s/\(gesture)g" }
    }

    private(set) var ownedSequences = 0
    private(set) var beforeOwnership = Counts()
    private(set) var whileStale = Counts()
    private(set) var afterLift = Counts()
    private(set) var momentumAfterLift = 0
    private(set) var withheldInTail = Counts()
    private(set) var longestWithheldInTailMilliseconds = 0
    private(set) var longestAfterLiftMilliseconds = 0
    private(set) var longestOwnedFrameGapMilliseconds = 0
    private(set) var longestLandingMilliseconds = 0
    var rejectedFrames = 0

    private static let countedScrollPhases: [Int64] = [0, 1, 2, 4, 8, 128]
    private static let countedGestureTypes: [UInt32] = [19, 20, 29, 30, 31]
    private static let otherScrollIndex = countedScrollPhases.count
    private static let firstGestureIndex = otherScrollIndex + 1
    private static let otherGestureIndex = firstGestureIndex + countedGestureTypes.count
    static let kindLabels = countedScrollPhases.map { "s\($0)" } + ["s?"] + countedGestureTypes.map { "g\($0)" } + ["g?"]
    static func kindIndex(_ kind: SuppressibleInputEvent, rawType: UInt32) -> Int {
        if case .scroll(let phase, _) = kind {
            return countedScrollPhases.firstIndex(of: phase) ?? otherScrollIndex
        }
        return countedGestureTypes.firstIndex(of: rawType).map { $0 + firstGestureIndex } ?? otherGestureIndex
    }
    private(set) var afterLiftKinds = [Int](repeating: 0, count: kindLabels.count)
    private(set) var tailKinds = [Int](repeating: 0, count: kindLabels.count)
    enum LiftTailEnd: Int, CaseIterable {
        case contacts, scrollBegan, mayBegin, beginGesture, cap
    }
    static let tailEndLabels = LiftTailEnd.allCases.map { "\($0)" }
    private(set) var tailEnds = [Int](repeating: 0, count: LiftTailEnd.allCases.count)
    private(set) var passedMadeBeforeLift = 0
    private(set) var longestDeliveryLagMilliseconds = 0

    static let liftWindow: TimeInterval = 2

    private var contactsDown = false
    private var landingTime: TimeInterval = 0
    private var lastFrameTime: TimeInterval = 0
    private var pendingBeforeOwnership = Counts()
    private var ownedLiftTime: TimeInterval?
    private var capCounted = false

    mutating func observe(contactCount: Int, ownedBefore: Bool, ownedAfter: Bool, now: TimeInterval) {
        if contactCount == 0 {
            if ownedBefore {
                ownedLiftTime = now
                capCounted = false
            }
            contactsDown = false
            pendingBeforeOwnership = Counts()
            return
        }
        if !contactsDown {
            contactsDown = true
            landingTime = now
            ownedLiftTime = nil
            pendingBeforeOwnership = Counts()
        } else if ownedBefore {
            longestOwnedFrameGapMilliseconds = max(longestOwnedFrameGapMilliseconds,
                                                   Self.milliseconds(now - lastFrameTime))
        }
        lastFrameTime = now
        if !ownedBefore, ownedAfter {
            ownedSequences &+= 1
            beforeOwnership.scroll &+= pendingBeforeOwnership.scroll
            beforeOwnership.gesture &+= pendingBeforeOwnership.gesture
            pendingBeforeOwnership = Counts()
            longestLandingMilliseconds = max(longestLandingMilliseconds, Self.milliseconds(now - landingTime))
        }
    }

    mutating func recordTailEnd(_ end: LiftTailEnd) { tailEnds[end.rawValue] &+= 1 }

    private mutating func recordTiming(eventTime: TimeInterval?, lift: TimeInterval, now: TimeInterval) {
        guard let eventTime else { return }
        if eventTime < lift { passedMadeBeforeLift &+= 1 }
        longestDeliveryLagMilliseconds = max(longestDeliveryLagMilliseconds, Self.milliseconds(now - eventTime))
    }

    mutating func recordPassed(_ kind: SuppressibleInputEvent, ownership: GestureInputOwnership, now: TimeInterval,
                               rawType: UInt32 = 0, eventTime: TimeInterval? = nil) {
        func add(_ counts: inout Counts) {
            if case .scroll = kind { counts.scroll &+= 1 } else { counts.gesture &+= 1 }
        }
        if ownership.ownsSequence {
            add(&whileStale)
        } else if contactsDown {
            add(&pendingBeforeOwnership)
        } else if let lift = ownedLiftTime, now - lift < Self.liftWindow {
            if case .scroll(_, let momentumPhase) = kind, momentumPhase != 0 {
                if momentumPhase == 1 { momentumAfterLift &+= 1 }
                return
            }
            add(&afterLift)
            afterLiftKinds[Self.kindIndex(kind, rawType: rawType)] &+= 1
            longestAfterLiftMilliseconds = max(longestAfterLiftMilliseconds, Self.milliseconds(now - lift))
            if ownership.liftTailPending, !ownership.inLiftTail(now: now), !capCounted {
                capCounted = true
                recordTailEnd(.cap)
            }
            recordTiming(eventTime: eventTime, lift: lift, now: now)
        }
    }

    mutating func recordWithheld(_ kind: SuppressibleInputEvent, ownership: GestureInputOwnership, now: TimeInterval,
                                 rawType: UInt32 = 0) {
        guard !ownership.ownsSequence, !contactsDown, let lift = ownedLiftTime else { return }
        switch kind {
        case .scroll(_, let momentumPhase) where momentumPhase != 0: return
        case .scroll: withheldInTail.scroll &+= 1
        default: withheldInTail.gesture &+= 1
        }
        tailKinds[Self.kindIndex(kind, rawType: rawType)] &+= 1
        longestWithheldInTailMilliseconds = max(longestWithheldInTailMilliseconds, Self.milliseconds(now - lift))
    }

    var summary: String {
        "owned=\(ownedSequences) before=\(beforeOwnership.summary) stale=\(whileStale.summary) "
            + "afterLift=\(afterLift.summary) afterLiftMs=\(longestAfterLiftMilliseconds) "
            + "momentumAfterLift=\(momentumAfterLift) tail=\(withheldInTail.summary) "
            + "tailMs=\(longestWithheldInTailMilliseconds) "
            + "landingMs=\(longestLandingMilliseconds) frameGapMs=\(longestOwnedFrameGapMilliseconds) "
            + "rejected=\(rejectedFrames) "
            + "afterLiftKinds=\(Self.labeled(afterLiftKinds, Self.kindLabels)) "
            + "tailKinds=\(Self.labeled(tailKinds, Self.kindLabels)) "
            + "tailEnds=\(Self.labeled(tailEnds, Self.tailEndLabels)) "
            + "madeBeforeLift=\(passedMadeBeforeLift) lagMs=\(longestDeliveryLagMilliseconds)"
    }

    private static func milliseconds(_ interval: TimeInterval) -> Int {
        Int((interval * 1000).rounded())
    }

    private static func labeled(_ counts: [Int], _ labels: [String]) -> String {
        let parts = zip(labels, counts).filter { $0.1 != 0 }.map { "\($0.0):\($0.1)" }
        return parts.isEmpty ? "-" : parts.joined(separator: ",")
    }
}
