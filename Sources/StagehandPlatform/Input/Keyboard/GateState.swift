import AppKit

enum KeyDestination {
    case pending(UInt64)
    case delivered(Int32)
    case discarded
}

struct GateState {
    var buffer = InputTransferBuffer<CGEvent>()
    var keyDestinations: [Int64: KeyDestination] = [:]
    var exemptKeys: Set<Int64> = []
    var navigationKeys: Set<Int64> = []
    var shortcutBindings = ShortcutBinding.defaults
    var tapIsAvailable = false
    var reservedTokens: [UInt64] = []
    var replayDestination: Int32?
    var hasPendingGestureCompletion: (@Sendable () -> Bool)?

    mutating func reserveTransfer() -> UInt64 {
        let token = buffer.begin()
        reservedTokens.append(token)
        return token
    }

    mutating func unreserve(_ token: UInt64) {
        reservedTokens.removeAll { $0 == token }
    }

    mutating func clearKeys() {
        keyDestinations.removeAll()
        exemptKeys.removeAll()
        navigationKeys.removeAll()
    }

    mutating func resolveDestinations(for token: UInt64, to resolved: KeyDestination) {
        for (key, destination) in keyDestinations {
            if case .pending(let pendingToken) = destination, pendingToken == token { keyDestinations[key] = resolved }
        }
    }

    mutating func abandon(_ token: UInt64) -> [CGEvent] {
        unreserve(token)
        resolveDestinations(for: token, to: .discarded)
        return buffer.take(token: token)
    }

    mutating func reset() -> Int {
        let count = buffer.removeAll()
        reservedTokens.removeAll()
        clearKeys()
        return count
    }

    mutating func removeAllTransfers() -> Int {
        let count = buffer.removeAll()
        for (key, destination) in keyDestinations {
            if case .pending = destination { keyDestinations[key] = .discarded }
        }
        reservedTokens.removeAll()
        return count
    }
}
