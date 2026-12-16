import AppKit
import Carbon
import os
import StagehandCore

@MainActor
public final class FocusInputGate {
    public var isAvailable: Bool { core.withLockUnchecked { $0.tapIsAvailable } && !isSecureInputEnabled }
    public var isSecureInputEnabled: Bool { secureInputEnabled() }
    var pendingEventCount: Int { core.withLockUnchecked { $0.buffer.eventCount } }
    public var onTransferExpired: ((UInt64) -> Void)?
    public var onInputDiscarded: ((Int) -> Void)?
    public var onAvailabilityChanged: (() -> Void)?
    public var onNavigationAction: ((NavigationAction) -> Void)?
    public var onBeforeKeyboardEvent: (() -> Void)?

    nonisolated static let maximumBufferedEvents = 128
    static let maximumActiveTransfers = 32
    static let defaultTransferTimeoutMilliseconds = 4_000
    static let tapReenableDelays: [DispatchTimeInterval] = [.milliseconds(250), .seconds(1), .seconds(5)]
    static let availabilityWatchInterval: DispatchTimeInterval = .milliseconds(200)

    let core = OSAllocatedUnfairLock(uncheckedState: GateState())
    private var deadlines: [UInt64: DispatchWorkItem] = [:]
    var tapThread: EventTapThread?
    var tapGeneration: UInt64 = 0
    var availabilityWatch: DispatchSourceTimer?
    private let transferTimeoutMilliseconds: Int
    let postEvent: (CGEvent, Int32) -> Void
    let secureInputEnabled: @Sendable () -> Bool
    let frontmostProcessIdentifier: () -> Int32?
    private let installsEventTap: Bool

    public init() {
        transferTimeoutMilliseconds = Self.defaultTransferTimeoutMilliseconds
        postEvent = { event, pid in event.postToPid(pid) }
        secureInputEnabled = { IsSecureEventInputEnabled() }
        frontmostProcessIdentifier = { NSWorkspace.shared.frontmostApplication?.resolvedProcessIdentifier }
        installsEventTap = true
    }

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
        for token in dropped { cancelDeadline(for: token) }
        if !adopted { scheduleDeadline(token) }
        startAvailabilityWatch()
        return token
    }

    func scheduleDeadline(_ token: UInt64) {
        let deadline = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.deadlines.removeValue(forKey: token)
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

    func cancelDeadline(for token: UInt64) {
        deadlines.removeValue(forKey: token)?.cancel()
    }

    func cancelAllDeadlines() {
        for deadline in deadlines.values { deadline.cancel() }
        deadlines.removeAll()
    }

    @discardableResult
    public func commitTransfer(token: UInt64, processIdentifier: Int32) -> HeldInputRelease? {
        guard processIdentifier > 0 else { cancelTransfer(token: token); return nil }
        cancelDeadline(for: token)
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
        cancelDeadline(for: token)
        let events = core.withLockUnchecked { $0.abandon(token) }
        if !events.isEmpty { onInputDiscarded?(events.count) }
        stopAvailabilityWatchIfIdle()
    }

    public func cancelTransferIfEmpty(token: UInt64) -> Bool {
        let removed = core.withLockUnchecked { state -> Bool in
            guard state.buffer.isEmpty(token: token) else { return false }
            _ = state.abandon(token)
            return true
        }
        guard removed else { return false }
        cancelDeadline(for: token)
        stopAvailabilityWatchIfIdle()
        return true
    }

    public func cancelAll() {
        cancelAllDeadlines()
        let count = core.withLockUnchecked { $0.removeAllTransfers() }
        stopAvailabilityWatchIfIdle()
        if count > 0 { onInputDiscarded?(count) }
    }
}
