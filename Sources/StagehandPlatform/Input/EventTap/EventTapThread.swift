import AppKit

final class EventTapThread: @unchecked Sendable {
    private let name: String
    private let createTap: (UnsafeMutableRawPointer) -> CFMachPort?
    private let setTapEnabled: (CFMachPort, Bool) -> Void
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
