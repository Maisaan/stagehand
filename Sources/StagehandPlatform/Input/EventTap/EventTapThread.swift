import AppKit

final class EventTapThread: @unchecked Sendable {
    private let name: String
    private let createTap: (UnsafeMutableRawPointer) -> CFMachPort?
    private let setTapEnabled: (CFMachPort, Bool) -> Void
    // Written on the tap thread before `ready` is signaled, then only read.
    private var tap: CFMachPort?
    private var runLoop: CFRunLoop?
    private let ready = DispatchSemaphore(value: 0)

    init(name: String, createTap: @escaping (UnsafeMutableRawPointer) -> CFMachPort?,
         setTapEnabled: @escaping (CFMachPort, Bool) -> Void = { CGEvent.tapEnable(tap: $0, enable: $1) }) {
        self.name = name
        self.createTap = createTap
        self.setTapEnabled = setTapEnabled
    }

    static func sessionTap(named name: String, eventsOfInterest mask: CGEventMask,
                           callback: @escaping CGEventTapCallBack) -> EventTapThread {
        EventTapThread(name: name, createTap: { context in
            CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                              eventsOfInterest: mask, callback: callback, userInfo: context)
        })
    }

    var isEnabled: Bool {
        guard let tap else { return false }
        return CGEvent.tapIsEnabled(tap: tap)
    }

    func start(callbackTarget: some AnyObject & Sendable) -> Bool {
        // The thread retains this object until its run loop exits after `stop()`.
        let thread = Thread { [self, callbackTarget] in
            let context = Unmanaged.passUnretained(callbackTarget).toOpaque()
            guard let tap = createTap(context) else {
                ready.signal()
                return
            }
            self.tap = tap
            runLoop = CFRunLoopGetCurrent()
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .defaultMode)
            setTapEnabled(tap, true)
            ready.signal()
            // Invalidating the tap from another thread does not wake this run loop, so
            // `stop()` also stops it. The validity check covers a stop that lands first.
            while CFMachPortIsValid(tap),
                  CFRunLoopRunInMode(.defaultMode, 1e10, false) != .stopped {}
        }
        thread.name = name
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return tap != nil
    }

    func reenable() {
        if let tap { setTapEnabled(tap, true) }
    }

    func stop() {
        guard let tap else { return }
        setTapEnabled(tap, false)
        CFMachPortInvalidate(tap)
        if let runLoop { CFRunLoopStop(runLoop) }
    }
}

extension CGEventType {
    var disablesTap: Bool {
        self == .tapDisabledByTimeout || self == .tapDisabledByUserInput
    }
}

func eventTapMask(for eventTypes: some Sequence<UInt32>) -> CGEventMask {
    eventTypes.reduce(0) { $0 | (CGEventMask(1) << CGEventMask($1)) }
}
