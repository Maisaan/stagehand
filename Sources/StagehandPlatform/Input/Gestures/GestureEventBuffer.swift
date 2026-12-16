/// Preserve lifecycle boundaries while dropping obsolete visual frames if the main thread is busy.
struct GestureEventBuffer {
    private var events: [(event: GestureNavigationEvent, axis: GestureAxis?, arrival: InputArrival?)] = []
    private var activeAxis: GestureAxis?
    /// Releases that `drain()` handed to main-actor delivery and that have not finished
    /// their handoff yet. The keyboard tap must keep treating them as pending: a batch may
    /// hold a `.began` whose preview does AX work before the `.ended` begins its transfer.
    private(set) var completionsInFlight = 0

    mutating func append(_ event: GestureNavigationEvent, arrival: InputArrival? = nil) {
        if case .began(let axis, _, _) = event { activeAxis = axis }
        let buffered = (event, activeAxis, arrival)
        if case .changed = event, case .changed = events.last?.event {
            events[events.count - 1] = buffered
        } else {
            events.append(buffered)
        }
        if case .ended = event { activeAxis = nil }
        if case .cancelled = event { activeAxis = nil }
    }

    /// A release is queued, or was drained for delivery and has not finished its handoff.
    var hasCompletion: Bool {
        completionsInFlight > 0 || events.contains { Self.isCompletion($0) }
    }

    private static func isCompletion(
        _ buffered: (event: GestureNavigationEvent, axis: GestureAxis?, arrival: InputArrival?)
    ) -> Bool {
        if case .ended = buffered.event { buffered.axis != nil } else { false }
    }

    /// Hands every queued event to delivery. Each completion stays counted until
    /// `completionDelivered()` is called for it.
    mutating func drain() -> [GestureNavigationEvent] {
        drainWithArrivals().map(\.event)
    }

    /// `drain()`, with the frame each event came from.
    mutating func drainWithArrivals() -> [(event: GestureNavigationEvent, arrival: InputArrival?)] {
        completionsInFlight += events.count { if case .ended = $0.event { true } else { false } }
        let result = events.map { ($0.event, $0.arrival) }
        events.removeAll(keepingCapacity: true)
        return result
    }

    /// Call after delivering one `.ended` from `drain()` has returned.
    mutating func completionDelivered() {
        completionsInFlight = max(0, completionsInFlight - 1)
    }

    /// Drops queued events without counting their completions as delivered work.
    mutating func removeAll() {
        events.removeAll(keepingCapacity: true)
    }

    /// A keyboard event can reach the main run loop before queued gesture delivery.
    /// Claim the release and its earlier preview events together so the model can resolve
    /// width-dependent completion before routing the keyboard event.
    mutating func takeCompletion() -> GestureNavigationCompletion? {
        for (index, buffered) in events.enumerated() {
            guard case .ended(let displacement, let velocity, let action, let mode) = buffered.event,
                  let axis = buffered.axis else { continue }
            events.removeFirst(index + 1)
            return GestureNavigationCompletion(
                axis: axis,
                displacement: displacement,
                velocity: velocity,
                recognizerAction: action,
                mode: mode,
                arrival: buffered.arrival
            )
        }
        return nil
    }

}
