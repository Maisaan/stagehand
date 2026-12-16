import Foundation

@MainActor
final class RecoveryLedger {
    let journal = WindowRecoveryJournal()
    var interrupted: Set<String>
    var missing: Set<String> = []
    var deferred: Set<String> = [] {
        didSet { if !deferred.isEmpty { startDeferredPoll() } }
    }
    var onDeferredPoll: (() -> Void)?
    private var deferredPollTask: Task<Void, Never>?

    init() {
        interrupted = Set(journal.records.keys)
    }

    var pending: Set<String> {
        interrupted.filter { journal.records[$0] != nil && !deferred.contains($0) }
    }

    func discard(windowID: String) {
        discard(windowIDs: [windowID])
    }

    func discard(windowIDs: Set<String>) {
        guard !windowIDs.isEmpty else { return }
        try? journal.remove(windowIDs: windowIDs)
        interrupted.subtract(windowIDs)
    }

    func cancelDeferredPoll() {
        deferredPollTask?.cancel()
    }

    private func startDeferredPoll() {
        guard deferredPollTask == nil else { return }
        deferredPollTask = Task { @MainActor [weak self] in
            defer { self?.deferredPollTask = nil }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(WindowTuning.deferredRecoveryPollSeconds)) }
                catch { return }
                guard let self, !Task.isCancelled else { return }
                self.onDeferredPoll?()
                if self.deferred.isEmpty { return }
            }
        }
    }
}
