import Foundation
import StagehandCore

struct NavigationGestureRecognizer: Sendable {
    static let landingCoordinateBounds = 0.015...0.985
    static let trackedCoordinateBounds = 0.0...1.0
    static let coherenceTolerance = 0.035
    static let axisLockDistance = 0.012
    static let axisLockRatio = 1.35
    static let ambiguousDiagonalDistance = 0.12
    static let velocitySampleWindow: TimeInterval = 0.08
    static let maximumVelocitySamples = 12
    static let velocityStaleInterval: TimeInterval = 0.1
    static let flickDisplacement = 0.02
    static let flickVelocity = 0.45
    static let commitDisplacement = 0.075

    let configuredFingerCount: Int
    private(set) var fingerCount: Int
    private var origin: [GestureContact] = []
    private var lastContacts: [GestureContact] = []
    private var lastTime: TimeInterval = 0
    private var samples: [(time: TimeInterval, displacement: Double)] = []
    private var axis: GestureAxis?
    private var finished = false
    private(set) var cancellationReason: String?
    private(set) var hasContactSequence = false
    var isDragging: Bool { axis != nil && !finished }

    init(fingerCount: Int = 4) {
        configuredFingerCount = fingerCount == 3 ? 3 : 4
        self.fingerCount = configuredFingerCount
    }

    static let heldDropFingerCount = 2

    mutating func useFingerCount(_ count: Int) {
        guard count != fingerCount, !hasContactSequence, !finished else { return }
        self = Self(fingerCount: configuredFingerCount)
        fingerCount = count
    }

    mutating func cancelUntilLift() {
        if hasContactSequence { finished = true }
    }

    mutating func update(contacts: [GestureContact], timestamp: TimeInterval) -> GestureNavigationEvent? {
        guard timestamp.isFinite, timestamp >= lastTime else { return cancel(reason: "timestamp") }
        if contacts.isEmpty {
            let event = finish(timestamp: timestamp)
            self = Self(fingerCount: configuredFingerCount)
            return event
        }
        let previousTimestamp = lastTime
        lastTime = timestamp
        guard !finished else { return nil }
        if contacts.count > fingerCount {
            return origin.isEmpty ? nil : cancel(reason: "extra-contact")
        }
        let coordinateBounds = origin.isEmpty ? Self.landingCoordinateBounds : Self.trackedCoordinateBounds
        for (index, contact) in contacts.enumerated() {
            guard contact.x.isFinite, contact.y.isFinite,
                  coordinateBounds.contains(contact.x), coordinateBounds.contains(contact.y),
                  !contacts[..<index].contains(where: { $0.id == contact.id }) else {
                return cancel(reason: "invalid-contact")
            }
        }
        guard contacts.count == fingerCount else { return lift(to: contacts, timestamp: timestamp) }
        let ordered = contacts.sorted { $0.id < $1.id }
        if origin.isEmpty {
            origin = ordered
            lastContacts = ordered
            hasContactSequence = true
            return nil
        }
        guard zip(ordered, origin).allSatisfy({ $0.0.id == $0.1.id }) else {
            return cancel(reason: "replacement-contact")
        }
        let (xTotal, yTotal) = zip(ordered, origin).reduce(into: (x: 0.0, y: 0.0)) { total, pair in
            total.x += pair.0.x - pair.1.x
            total.y += pair.0.y - pair.1.y
        }
        let dx = xTotal / Double(fingerCount)
        let dy = yTotal / Double(fingerCount)
        if axis == nil,
           !zip(ordered, origin).allSatisfy({
               abs(($0.0.x - $0.1.x) - dx) < Self.coherenceTolerance
                   && abs(($0.0.y - $0.1.y) - dy) < Self.coherenceTolerance
           }) {
            return cancel(reason: "incoherent-movement")
        }
        defer { lastContacts = ordered }
        if let axis {
            let displacement = axis == .horizontal ? dx : dy
            let previousDisplacement = samples.last?.displacement
            record(displacement: displacement, timestamp: timestamp)
            guard displacement != previousDisplacement else { return nil }
            return .changed(displacement: displacement, velocity: velocity(at: timestamp))
        }
        return lockAxis(dx: dx, dy: dy, previousTimestamp: previousTimestamp, timestamp: timestamp)
    }

    private mutating func lift(to contacts: [GestureContact], timestamp: TimeInterval) -> GestureNavigationEvent? {
        guard !origin.isEmpty else { return nil }
        guard contacts.allSatisfy({ contact in origin.contains(where: { $0.id == contact.id }) }) else { return cancel(reason: "replacement-on-lift") }
        if let axis, let previousDisplacement = samples.last?.displacement {
            let deltas = contacts.compactMap { contact -> (x: Double, y: Double)? in
                guard let previous = lastContacts.first(where: { $0.id == contact.id }) else { return nil }
                return (contact.x - previous.x, contact.y - previous.y)
            }
            guard deltas.count == contacts.count else { return cancel(reason: "missing-lift-history") }
            let dx = deltas.reduce(0) { $0 + $1.x } / Double(deltas.count)
            let dy = deltas.reduce(0) { $0 + $1.y } / Double(deltas.count)
            guard deltas.allSatisfy({ abs($0.x - dx) < Self.coherenceTolerance && abs($0.y - dy) < Self.coherenceTolerance }) else { return cancel(reason: "incoherent-lift") }
            record(displacement: previousDisplacement + (axis == .horizontal ? dx : dy), timestamp: timestamp)
        }
        return finish(timestamp: timestamp)
    }

    private mutating func lockAxis(dx: Double, dy: Double, previousTimestamp: TimeInterval,
                                   timestamp: TimeInterval) -> GestureNavigationEvent? {
        let x = abs(dx), y = abs(dy)
        guard max(x, y) >= Self.axisLockDistance else { return nil }
        let lockedAxis: GestureAxis
        if x >= y * Self.axisLockRatio { lockedAxis = .horizontal }
        else if y >= x * Self.axisLockRatio { lockedAxis = .vertical }
        else {
            return max(x, y) >= Self.ambiguousDiagonalDistance ? cancel(reason: "ambiguous-diagonal") : nil
        }
        axis = lockedAxis
        let displacement = lockedAxis == .horizontal ? dx : dy
        let previousDisplacement = zip(lastContacts, origin).reduce(0.0) { sum, pair in
            sum + (lockedAxis == .horizontal ? pair.0.x - pair.1.x : pair.0.y - pair.1.y)
        } / Double(fingerCount)
        samples = [(previousTimestamp, previousDisplacement)]
        record(displacement: displacement, timestamp: timestamp)
        return .began(axis: lockedAxis, displacement: displacement, mode: .plain)
    }

    private mutating func record(displacement: Double, timestamp: TimeInterval) {
        samples.append((timestamp, displacement))
        while samples.count > 2
            && (samples[1].time < timestamp - Self.velocitySampleWindow || samples.count > Self.maximumVelocitySamples) {
            samples.removeFirst()
        }
    }

    private func velocity(at timestamp: TimeInterval) -> Double {
        guard let first = samples.first, let last = samples.last,
              timestamp - last.time <= Self.velocityStaleInterval, last.time > first.time else { return 0 }
        return (last.displacement - first.displacement) / (last.time - first.time)
    }

    private mutating func finish(timestamp: TimeInterval) -> GestureNavigationEvent? {
        guard !finished else { return nil }
        finished = true
        guard let axis, let displacement = samples.last?.displacement else { return nil }
        let velocity = velocity(at: timestamp)
        let flick = abs(displacement) >= Self.flickDisplacement && abs(velocity) >= Self.flickVelocity
            && displacement * velocity > 0
        let committed = abs(displacement) >= Self.commitDisplacement || flick
        let action: NavigationAction?
        if !committed { action = nil }
        else if axis == .horizontal { action = displacement < 0 ? .focusNext : .focusPrevious }
        else { action = displacement > 0 ? .focusPaneBelow : .focusPaneAbove }
        return .ended(displacement: displacement, velocity: velocity, action: action, mode: .plain)
    }

    private mutating func cancel(reason: String) -> GestureNavigationEvent? {
        let wasDragging = isDragging
        cancellationReason = reason
        finished = true
        return wasDragging ? .cancelled : nil
    }
}
