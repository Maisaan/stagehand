import AppKit

extension FocusInputGate {
    func startAvailabilityWatch() {
        guard availabilityWatch == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + Self.availabilityWatchInterval, repeating: Self.availabilityWatchInterval)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            MainActor.assumeIsolated {
                guard self.core.withLockUnchecked({ $0.buffer.transferCount > 0 }) else {
                    self.stopAvailabilityWatchIfIdle()
                    return
                }
                if !self.isAvailable { self.cancelAllForAvailabilityChange() }
            }
        }
        timer.resume()
        availabilityWatch = timer
    }

    func stopAvailabilityWatchIfIdle() {
        guard core.withLockUnchecked({ $0.buffer.transferCount == 0 }) else { return }
        availabilityWatch?.cancel()
        availabilityWatch = nil
    }

    private func cancelAllForAvailabilityChange() {
        cancelAllDeadlines()
        let count = core.withLockUnchecked { $0.reset() }
        stopAvailabilityWatchIfIdle()
        if count > 0 { onInputDiscarded?(count) }
        onAvailabilityChanged?()
    }
}
