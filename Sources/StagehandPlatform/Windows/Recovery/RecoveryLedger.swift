import Foundation

@MainActor
final class RecoveryLedger {
    let journal = WindowRecoveryJournal()
    var interrupted: Set<String>
    var missing: Set<String> = []
    /// Records whose window was minimized when restoration was attempted and did not
    /// accept a frame write. They do not block Start; the frame is written when AX
    /// reports the window de-miniaturized, or by the next recovery pass.
    var deferred: Set<String> = [] {
        didSet { if !deferred.isEmpty { startDeferredPoll() } }
    }
    var onDeferredPoll: (() -> Void)?
    private var deferredPollTask: Task<Void, Never>?

    init() {
        interrupted = Set(journal.records.keys)
    }

    /// Windows an earlier pass could not put back. Each still has a journal record.
    var pending: Set<String> {
        interrupted.filter { journal.records[$0] != nil && !deferred.contains($0) }
    }

    func discard(windowID: String) {
        try? journal.remove(windowID: windowID)
        interrupted.remove(windowID)
    }

    func cancelDeferredPoll() {
        deferredPollTask?.cancel()
    }

    /// Journal records whose window was minimized when restoration was refused. They
    /// are retried here independently of tracking or admission: the recovery pass
    /// only runs before Start, the de-miniaturize route only fires for a tracked
    /// window, and a minimized window is never admitted by a scan.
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
