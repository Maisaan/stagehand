import AppKit
import Carbon
import os
import StagehandCore

/// Buffers keyboard events only during an explicitly requested focus transfer.
/// Call commit only after the destination application's focused window has been verified.
/// Failed transfers discard buffered input with a mandatory UI notification callback rather
/// than send it to an unverified window. This is not protection against secure input mode.
///
/// The event tap runs on its own thread (`EventTapThread.startKeyboardTap`): every keystroke on the system
/// waits for its callback, so the decision to consume or pass an event is made under a lock
/// without touching the main thread. Callbacks and event posting hop to the main actor.
@MainActor
public final class FocusInputGate {
    public var isAvailable: Bool { core.withLockUnchecked { $0.tapIsAvailable } && !isSecureInputEnabled }
    public var isSecureInputEnabled: Bool { secureInputEnabled() }
    /// Events held for transfers that have not been committed or cancelled.
    var pendingEventCount: Int { core.withLockUnchecked { $0.buffer.eventCount } }
    public var onTransferExpired: ((UInt64) -> Void)?
    public var onInputDiscarded: ((Int) -> Void)?
    public var onAvailabilityChanged: (() -> Void)?
    public var onNavigationAction: ((NavigationAction) -> Void)?
    /// Runs on the main actor after the tap thread buffered a key into a provisional
    /// transfer. The caller must resolve any pending trackpad release and begin its focus
    /// transfer synchronously, leaving activation to queued work.
    public var onBeforeKeyboardEvent: (() -> Void)?

    /// Stamped into `eventSourceUserData` on replayed events so the tap passes them through ("STGHAND").
    nonisolated static let eventMarker: Int64 = 0x53544748414E44
    /// Total events held across all transfers before the owning transfer is abandoned.
    nonisolated static let maximumBufferedEvents = 128
    /// Transfers without typing beyond this count are dropped oldest first when another begins.
    static let maximumActiveTransfers = 32
    // Focus may need a longer confirmation window when AX is slow. Keep input
    // buffered beyond that window, then discard it if the transfer still stalls.
    static let defaultTransferTimeoutMilliseconds = 4_000
    /// Delays before re-enabling a tap that macOS disabled. The last delay repeats.
    static let tapReenableDelays: [DispatchTimeInterval] = [.milliseconds(250), .seconds(1), .seconds(5)]
    /// How often a pending transfer re-checks Secure Input and tap availability.
    static let availabilityWatchInterval: DispatchTimeInterval = .milliseconds(200)

    let core = OSAllocatedUnfairLock(uncheckedState: GateState())
    var deadlines: [UInt64: DispatchWorkItem] = [:]
    var tapThread: EventTapThread?
    var tapGeneration: UInt64 = 0
    var availabilityWatch: DispatchSourceTimer?
    private let transferTimeoutMilliseconds: Int
    let postEvent: (CGEvent, Int32) -> Void
    let secureInputEnabled: @Sendable () -> Bool
    let frontmostProcessIdentifier: () -> Int32?
    /// Tests drive `processKeyboardEvent` directly and must never capture real typing.
    private let installsEventTap: Bool

    public init() {
        transferTimeoutMilliseconds = Self.defaultTransferTimeoutMilliseconds
        postEvent = { event, pid in event.postToPid(pid) }
        secureInputEnabled = { IsSecureEventInputEnabled() }
        frontmostProcessIdentifier = { NSWorkspace.shared.frontmostApplication?.resolvedProcessIdentifier }
        installsEventTap = true
    }

    /// Test seam. Secure Input defaults to off so synthetic routing does not depend on
    /// whether a password field happens to be focused on the machine running the tests.
    init(transferTimeoutMilliseconds: Int = defaultTransferTimeoutMilliseconds, installsEventTap: Bool = false,
         secureInputEnabled: @escaping @Sendable () -> Bool = { false },
         frontmostProcessIdentifier: @escaping () -> Int32? = { nil },
         postEvent: @escaping (CGEvent, Int32) -> Void) {
        self.transferTimeoutMilliseconds = transferTimeoutMilliseconds
        self.installsEventTap = installsEventTap
        self.secureInputEnabled = secureInputEnabled
        self.frontmostProcessIdentifier = frontmostProcessIdentifier
        self.postEvent = postEvent
    }

    isolated deinit {
        onAvailabilityChanged = nil
        onInputDiscarded = nil
        stop()
    }

    public func start() {
        guard installsEventTap else {
            core.withLockUnchecked { $0.tapIsAvailable = true }
            onAvailabilityChanged?()
            return
        }
        if tapThread != nil {
            guard !core.withLockUnchecked({ $0.tapIsAvailable }) else { return }
            removeTap()
        }
        guard AXIsProcessTrusted() else {
            setTapAvailable(false)
            return
        }
        let handler = KeyboardTapHandler { [weak self] type, event in
            self?.receiveFromTap(type: type, event: event) ?? false
        }
        guard let thread = EventTapThread.startKeyboardTap(handler: handler) else {
            setTapAvailable(false)
            return
        }
        tapThread = thread
        tapGeneration &+= 1
        setTapAvailable(true)
    }

    public func setShortcutBindings(_ bindings: [ShortcutBinding]) {
        core.withLockUnchecked { $0.shortcutBindings = bindings }
    }

    /// The tap thread asks this before routing a key that no transfer owns. When a trackpad
    /// release is still waiting for main-queue delivery, the key is held until the release
    /// has been resolved, so it cannot reach the window the gesture is leaving.
    public func setPendingGestureCompletionCheck(_ check: (@Sendable () -> Bool)?) {
        core.withLockUnchecked { $0.hasPendingGestureCompletion = check }
    }

    public func stop() {
        cancelAll()
        removeTap()
        core.withLockUnchecked { $0.clearKeys() }
        setTapAvailable(false)
    }

    func setTapAvailable(_ available: Bool) {
        core.withLockUnchecked { $0.tapIsAvailable = available }
        onAvailabilityChanged?()
    }

    private func removeTap() {
        tapThread?.stop()
        tapThread = nil
        tapGeneration &+= 1
    }

    public func beginTransfer() -> UInt64 {
        let (token, adopted, dropped) = core.withLockUnchecked { state -> (UInt64, Bool, [UInt64]) in
            while !state.reservedTokens.isEmpty {
                let reserved = state.reservedTokens.removeFirst()
                if state.buffer.contains(token: reserved) { return (reserved, true, []) }
            }
            let token = state.buffer.begin()
            let dropped = state.buffer.removeOldestEmptyTransfers(keepingAtMost: Self.maximumActiveTransfers)
            return (token, false, dropped)
        }
        for token in dropped { deadlines.removeValue(forKey: token)?.cancel() }
        if !adopted { scheduleDeadline(token) }
        startAvailabilityWatch()
        return token
    }

    func scheduleDeadline(_ token: UInt64) {
        let deadline = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.deadlines.removeValue(forKey: token)
            // The tap thread may already have cancelled this transfer when macOS disabled the tap.
            guard self.core.withLockUnchecked({ $0.buffer.contains(token: token) }) else { return }
            self.cancelTransfer(token: token)
            self.onTransferExpired?(token)
        }
        deadlines[token] = deadline
        DispatchQueue.main.asyncAfter(
            deadline: .now() + .milliseconds(transferTimeoutMilliseconds),
            execute: deadline
        )
    }

    /// Returns what was held and when its replay was posted; nil when the transfer had
    /// already ended or is cancelled here.
    @discardableResult
    public func commitTransfer(token: UInt64, processIdentifier: Int32) -> HeldInputRelease? {
        guard processIdentifier > 0 else { cancelTransfer(token: token); return nil }
        deadlines.removeValue(forKey: token)?.cancel()
        let committed = ProcessInfo.processInfo.systemUptime
        let (events, began) = core.withLockUnchecked { state -> ([CGEvent], TimeInterval?) in
            state.unreserve(token)
            let began = state.buffer.beganUptime(token: token)
            let events = state.buffer.take(token: token)
            state.resolveDestinations(for: token, to: .delivered(processIdentifier))
            if !events.isEmpty { state.replayDestination = processIdentifier }
            return (events, began)
        }
        let oldestHeldEventUptime = events.first.flatMap { eventUptime($0.timestamp, now: committed) }
        for event in events { post(event, processIdentifier: processIdentifier) }
        if !events.isEmpty { core.withLockUnchecked { $0.replayDestination = nil } }
        stopAvailabilityWatchIfIdle()
        guard let began else { return nil }
        return HeldInputRelease(heldEvents: events.count, transferAge: committed - began,
                                oldestHeldEventAge: oldestHeldEventUptime.map { committed - $0 },
                                postedUptime: ProcessInfo.processInfo.systemUptime)
    }

    public func cancelTransfer(token: UInt64) {
        deadlines.removeValue(forKey: token)?.cancel()
        let events = core.withLockUnchecked { $0.abandon(token) }
        if !events.isEmpty { onInputDiscarded?(events.count) }
        stopAvailabilityWatchIfIdle()
    }

    /// Only visual-only navigation may be skipped. A transfer that owns typing
    /// must still visit and verify its original destination. The check and the removal
    /// share one lock section, so a key the tap captures in between is kept, not dropped.
    public func cancelTransferIfEmpty(token: UInt64) -> Bool {
        let removed = core.withLockUnchecked { state -> Bool in
            guard state.buffer.isEmpty(token: token) else { return false }
            _ = state.abandon(token)
            return true
        }
        guard removed else { return false }
        deadlines.removeValue(forKey: token)?.cancel()
        stopAvailabilityWatchIfIdle()
        return true
    }

    public func cancelAll() {
        for deadline in deadlines.values { deadline.cancel() }
        deadlines.removeAll()
        let count = core.withLockUnchecked { $0.removeAllTransfers() }
        stopAvailabilityWatchIfIdle()
        if count > 0 { onInputDiscarded?(count) }
    }
}
