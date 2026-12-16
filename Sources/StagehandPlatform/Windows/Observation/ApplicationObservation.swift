import ApplicationServices

enum WindowAvailabilityChange: Equatable {
    case destroyed
    case minimized
    case restored
}

func windowAvailabilityChange(for notification: String) -> WindowAvailabilityChange? {
    switch notification {
    case kAXUIElementDestroyedNotification: .destroyed
    case kAXWindowMiniaturizedNotification: .minimized
    case kAXWindowDeminiaturizedNotification: .restored
    default: nil
    }
}

struct ApplicationObservation {
    static let notifications = [kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification,
                                kAXApplicationHiddenNotification, kAXApplicationShownNotification,
                                kAXSheetCreatedNotification]
    private(set) var pending = ApplicationObservation.notifications

    var registered: [String] { Self.notifications.filter { !pending.contains($0) } }

    mutating func register(using subscribe: (String) -> AXError) -> Bool {
        guard !pending.isEmpty else { return false }
        pending = pending.filter { subscribe($0) == .cannotComplete }
        return !pending.isEmpty
    }
}
