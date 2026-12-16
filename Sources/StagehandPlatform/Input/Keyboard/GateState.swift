import AppKit

enum KeyDestination {
    case pending(UInt64)
    case delivered(Int32)
    case discarded
}

/// Everything the tap thread and the main actor share. Guarded by `FocusInputGate.core`.
struct GateState {
    var buffer = InputTransferBuffer<CGEvent>()
    var keyDestinations: [Int64: KeyDestination] = [:]
    var exemptKeys: Set<Int64> = []
    var navigationKeys: Set<Int64> = []
    var shortcutBindings = ShortcutBinding.defaults
    var tapIsAvailable = false
    /// Transfers the tap thread began before the main actor could: one per navigation chord
    /// it consumed, and one for typing that followed a trackpad release whose main-queue
    /// delivery was still pending. `beginTransfer` adopts them oldest first, so the typing
    /// captured after a chord belongs to that chord's navigation and not to whatever
    /// transfer happened to be newest while main was busy.
    var reservedTokens: [UInt64] = []
    /// Set while a committed transfer is being replayed on the main actor. A fresh key that
    /// arrives on the tap thread meanwhile is routed to the same process through the main
    /// queue, so it cannot overtake the replay by passing through the tap.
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

    /// Forget held-key bookkeeping. Call whenever the tap stops seeing events, so a key-up
    /// that bypassed the tap cannot route a later press.
    mutating func clearKeys() {
        keyDestinations.removeAll()
        exemptKeys.removeAll()
        navigationKeys.removeAll()
    }

    /// Points every key still pending on the transfer at its final destination.
    mutating func resolveDestinations(for token: UInt64, to resolved: KeyDestination) {
        for (key, destination) in keyDestinations {
            if case .pending(let pendingToken) = destination, pendingToken == token { keyDestinations[key] = resolved }
        }
    }

    /// Ends one transfer without delivering it and returns its held events.
    mutating func abandon(_ token: UInt64) -> [CGEvent] {
        unreserve(token)
        resolveDestinations(for: token, to: .discarded)
        return buffer.take(token: token)
    }

    /// Ends every transfer and forgets every key; returns the number of held events.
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
