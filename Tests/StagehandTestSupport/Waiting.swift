import Foundation

public let generousWaitTimeout: Duration = .seconds(5)

@MainActor
@discardableResult
public func waitUntil(timeout: Duration = generousWaitTimeout, _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while !condition(), ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}
