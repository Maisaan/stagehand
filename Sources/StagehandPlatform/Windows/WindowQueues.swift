import Foundation

enum WindowQueues {
    static let scan = DispatchQueue(label: "app.stagehand.scan-accessibility", qos: .userInitiated)
    static let focusAccessibility = DispatchQueue(label: "app.stagehand.focus-accessibility", qos: .userInteractive)
    static let focusObservation = DispatchQueue(label: "app.stagehand.focus-observation", qos: .userInitiated)
    static let frameRead = DispatchQueue(label: "app.stagehand.frame-read", qos: .userInitiated, attributes: .concurrent)
    static let companionPanel = DispatchQueue(label: "app.stagehand.companion-panel", qos: .userInteractive)

    nonisolated(nonsending) static func result<T: Sendable>(on queue: DispatchQueue,
                                                            of work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }
}
