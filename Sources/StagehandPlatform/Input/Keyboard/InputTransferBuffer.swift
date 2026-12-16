import Foundation

/// Queued keyboard events per input transfer, kept apart from the event tap's state.
struct InputTransferBuffer<Event> {
    private var nextToken: UInt64 = 0
    private var transfers: [(token: UInt64, began: TimeInterval, events: [Event])] = []
    var latestToken: UInt64? { transfers.last?.token }
    var eventCount: Int { transfers.reduce(0) { $0 + $1.events.count } }
    var transferCount: Int { transfers.count }
    var tokens: [UInt64] { transfers.map(\.token) }
    func contains(token: UInt64) -> Bool { transfers.contains { $0.token == token } }
    func isEmpty(token: UInt64) -> Bool { transfers.first { $0.token == token }?.events.isEmpty == true }
    func beganUptime(token: UInt64) -> TimeInterval? { transfers.first { $0.token == token }?.began }

    mutating func begin(at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> UInt64 {
        nextToken &+= 1
        transfers.append((nextToken, uptime, []))
        return nextToken
    }

    @discardableResult
    mutating func append(_ event: Event, token: UInt64) -> Bool {
        guard let index = transfers.firstIndex(where: { $0.token == token }) else { return false }
        transfers[index].events.append(event)
        return true
    }

    mutating func take(token: UInt64) -> [Event] {
        guard let index = transfers.firstIndex(where: { $0.token == token }) else { return [] }
        return transfers.remove(at: index).events
    }

    mutating func removeAll() -> Int {
        let count = eventCount
        transfers.removeAll()
        return count
    }

    /// Drops the oldest transfers that hold no events until at most `limit` remain.
    /// Transfers with events are never dropped here; they own typing.
    mutating func removeOldestEmptyTransfers(keepingAtMost limit: Int) -> [UInt64] {
        var dropped: [UInt64] = []
        while transfers.count > limit,
              let index = transfers.firstIndex(where: { $0.events.isEmpty && $0.token != latestToken }) {
            dropped.append(transfers.remove(at: index).token)
        }
        return dropped
    }
}
