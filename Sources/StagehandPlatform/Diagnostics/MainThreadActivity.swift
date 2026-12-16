import Foundation

public enum MainThreadActivity {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var enabled = false
    nonisolated(unsafe) private static var labels: [String] = []
    nonisolated(unsafe) private static var appCalls = 0

    public static var isEnabled: Bool { lock.withLock { enabled } }

    public static func setEnabled(_ value: Bool) {
        lock.withLock {
            enabled = value
            if !value { labels.removeAll() }
        }
    }

    public static var current: String? {
        lock.withLock {
            guard let first = labels.first else { return nil }
            return ([first] + labels.dropFirst().suffix(2)).joined(separator: " > ")
        }
    }

    public static func takeAppCallCount() -> Int {
        lock.withLock {
            defer { appCalls = 0 }
            return appCalls
        }
    }

    @discardableResult
    public static func during<T>(_ label: @autoclosure () -> String, _ work: () throws -> T) rethrows -> T {
        guard Thread.isMainThread, lock.withLock({ enabled }) else { return try work() }
        let text = label()
        let appCall = text.hasPrefix("read ") || text.hasPrefix("write ")
        lock.withLock {
            labels.append(text)
            if appCall { appCalls += 1 }
        }
        defer { lock.withLock { if !labels.isEmpty { labels.removeLast() } } }
        return try work()
    }
}
