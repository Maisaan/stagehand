import AppKit

public enum OwnerInputKind: String, CaseIterable, Sendable {
    case keyboard, mouse, scroll, gesture

    private static let eventTypes: [OwnerInputKind: [UInt32]] = [
        .keyboard: [CGEventType.keyDown, .keyUp, .flagsChanged].map(\.rawValue),
        .mouse: [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
                 .rightMouseDown, .rightMouseUp, .rightMouseDragged,
                 .otherMouseDown, .otherMouseUp, .otherMouseDragged].map(\.rawValue),
        .scroll: [CGEventType.scrollWheel.rawValue],
        .gesture: [NSEvent.EventType.gesture, .beginGesture, .endGesture, .magnify, .swipe, .rotate,
                   .smartMagnify, .pressure, .directTouch].map { UInt32($0.rawValue) }
    ]

    private static let kindByEventType: [UInt32: OwnerInputKind] = Dictionary(
        eventTypes.flatMap { kind, types in types.map { ($0, kind) } }, uniquingKeysWith: { first, _ in first })

    static let eventMask: CGEventMask = kindByEventType.keys.reduce(0) { $0 | (CGEventMask(1) << CGEventMask($1)) }

    init?(eventType: UInt32) {
        guard let kind = Self.kindByEventType[eventType] else { return nil }
        self = kind
    }
}

public struct OwnerInputTally: Equatable, Sendable {
    public private(set) var counts: [OwnerInputKind: Int] = [:]
    public private(set) var secondsToFirstEvent: TimeInterval?

    public init() {}

    public var total: Int { counts.values.reduce(0, +) }

    mutating func record(_ kind: OwnerInputKind, secondsSinceStart: TimeInterval) {
        counts[kind, default: 0] += 1
        secondsToFirstEvent = min(secondsToFirstEvent ?? secondsSinceStart, secondsSinceStart)
    }
}

public enum OwnerInputReading: Equatable, Sendable {
    case observed(OwnerInputTally)
    case unknown(reason: String)

    public var touched: Bool {
        if case .observed(let tally) = self { return tally.total > 0 }
        return false
    }

    public var summary: String {
        switch self {
        case .unknown(let reason):
            return "unknown (\(reason))"
        case .observed(let tally) where tally.total == 0:
            return "none"
        case .observed(let tally):
            let kinds = OwnerInputKind.allCases.compactMap { kind in
                tally.counts[kind].map { "\(kind.rawValue) \($0)" }
            }
            let first = tally.secondsToFirstEvent.map { String(format: ", first at %.1f s", $0) } ?? ""
            return "\(tally.total) (\(kinds.joined(separator: ", ")))\(first)"
        }
    }
}

/// CGEvents carry the process ID of the process that created them, so anything not
/// created by `syntheticSourcePIDs` counts, whatever its source state.
struct OwnerInputRecorder: Sendable {
    let syntheticSourcePIDs: Set<Int64>
    let startedAt: TimeInterval
    private(set) var tally = OwnerInputTally()
    private(set) var blindSpot: String?

    init(syntheticSourcePIDs: Set<Int64>, startedAt: TimeInterval) {
        self.syntheticSourcePIDs = syntheticSourcePIDs
        self.startedAt = startedAt
    }

    mutating func receive(eventType: UInt32, sourcePID: Int64, at uptime: TimeInterval) {
        guard !syntheticSourcePIDs.contains(sourcePID), let kind = OwnerInputKind(eventType: eventType) else { return }
        tally.record(kind, secondsSinceStart: max(0, uptime - startedAt))
    }

    mutating func noteBlindSpot(_ reason: String) {
        if blindSpot == nil { blindSpot = reason }
    }

    /// Input that was seen proves a touch even when some could have been missed.
    var reading: OwnerInputReading {
        if tally.total == 0, let blindSpot { return .unknown(reason: blindSpot) }
        return .observed(tally)
    }
}
