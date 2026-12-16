import AppKit
import Carbon
import os

/// HIDIdleTime cannot tell a touched run from an untouched one: synthetic events reset it.
public final class OwnerInputMonitor: @unchecked Sendable {
    struct Environment {
        var inputHiddenReason: () -> String?
        var createTap: (CGEventMask, @escaping CGEventTapCallBack, UnsafeMutableRawPointer) -> CFMachPort?
        var setTapEnabled: (CFMachPort, Bool) -> Void = { CGEvent.tapEnable(tap: $0, enable: $1) }

        static var live: Environment {
            Environment(
                inputHiddenReason: {
                    if !AXIsProcessTrusted() { return "no Accessibility permission, so keys are hidden from the tap" }
                    if IsSecureEventInputEnabled() { return "Secure Keyboard Entry is on, so keys are hidden from the tap" }
                    return nil
                },
                createTap: { mask, callback, context in
                    // HID level sees real input before any session tap, Stagehand's included, can hold or drop it.
                    CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .listenOnly,
                                      eventsOfInterest: mask, callback: callback, userInfo: context)
                }
            )
        }
    }

    private let environment: Environment
    private let syntheticSourcePIDs: Set<Int64>
    private let recorder: OSAllocatedUnfairLock<OwnerInputRecorder?> = .init(initialState: nil)
    private var tapThread: EventTapThread?
    private var started = false
    private var finalReading: OwnerInputReading?

    public convenience init(syntheticSourcePIDs: Set<pid_t> = [ProcessInfo.processInfo.processIdentifier]) {
        self.init(syntheticSourcePIDs: syntheticSourcePIDs, environment: .live)
    }

    init(syntheticSourcePIDs: Set<pid_t>, environment: Environment) {
        self.syntheticSourcePIDs = Set(syntheticSourcePIDs.map(Int64.init))
        self.environment = environment
    }

    /// Call once, from the thread that will call `stop()`.
    public func start() {
        guard !started else { return }
        started = true
        var initial = OwnerInputRecorder(syntheticSourcePIDs: syntheticSourcePIDs,
                                         startedAt: ProcessInfo.processInfo.systemUptime)
        if let hidden = environment.inputHiddenReason() { initial.noteBlindSpot(hidden) }
        let recorderAtStart = initial
        recorder.withLock { $0 = recorderAtStart }
        let createTap = environment.createTap
        let thread = EventTapThread(name: "Stagehand owner input tap", createTap: { context in
            createTap(OwnerInputKind.eventMask, ownerInputTapCallback, context)
        }, setTapEnabled: environment.setTapEnabled)
        tapThread = thread
        if !thread.start(callbackTarget: self) { noteBlindSpot("the input tap could not be created") }
    }

    public func stop() -> OwnerInputReading {
        if let finalReading { return finalReading }
        if let hidden = environment.inputHiddenReason() { noteBlindSpot(hidden) }
        // Close the recording before teardown: disabling the tap makes macOS call back with tapDisabledByUserInput.
        let reading = recorder.withLock { recording in
            defer { recording = nil }
            return recording?.reading
        } ?? .unknown(reason: "the monitor was not started")
        finalReading = reading
        tapThread?.stop()
        return reading
    }

    fileprivate func receive(eventType: UInt32, sourcePID: Int64, at uptime: TimeInterval) {
        recorder.withLock { $0?.receive(eventType: eventType, sourcePID: sourcePID, at: uptime) }
    }

    fileprivate func tapWasDisabled(_ type: CGEventType) {
        let reason = type == .tapDisabledByTimeout
            ? "the input tap timed out and macOS paused it during the run"
            : "macOS disabled the input tap for user input during the run"
        let stillRecording = recorder.withLock { recording in
            recording?.noteBlindSpot(reason)
            return recording != nil
        }
        if stillRecording { tapThread?.reenable() }
    }

    private func noteBlindSpot(_ reason: String) {
        recorder.withLock { $0?.noteBlindSpot(reason) }
    }
}

private let ownerInputTapCallback: CGEventTapCallBack = { _, type, event, context in
    guard let context else { return Unmanaged.passUnretained(event) }
    let monitor = Unmanaged<OwnerInputMonitor>.fromOpaque(context).takeUnretainedValue()
    if type.disablesTap {
        monitor.tapWasDisabled(type)
    } else {
        let now = ProcessInfo.processInfo.systemUptime
        monitor.receive(eventType: type.rawValue, sourcePID: event.getIntegerValueField(.eventSourceUnixProcessID),
                        at: eventUptime(event.timestamp, now: now) ?? now)
    }
    return Unmanaged.passUnretained(event)
}
