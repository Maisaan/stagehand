import AppKit

private let keyboardTapCallback: CGEventTapCallBack = { _, type, event, context in
    guard let context else { return Unmanaged.passUnretained(event) }
    let handler = Unmanaged<KeyboardTapHandler>.fromOpaque(context).takeUnretainedValue()
    return handler.handle(type, event) ? nil : Unmanaged.passUnretained(event)
}

private let keyboardEventMask = eventTapMask(for: [CGEventType.keyDown.rawValue, CGEventType.keyUp.rawValue])

final class KeyboardTapHandler: Sendable {
    let handle: @Sendable (CGEventType, CGEvent) -> Bool

    init(handle: @escaping @Sendable (CGEventType, CGEvent) -> Bool) {
        self.handle = handle
    }
}

extension EventTapThread {
    static func startKeyboardTap(handler: KeyboardTapHandler) -> EventTapThread? {
        let tapThread = sessionTap(named: "Stagehand keyboard tap", eventsOfInterest: keyboardEventMask,
                                   callback: keyboardTapCallback)
        return tapThread.start(callbackTarget: handler) ? tapThread : nil
    }
}
