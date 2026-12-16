import AppKit
import StagehandCore
import StagehandPlatform

extension StagehandModel {
    func dismissWarning() { warning = nil }

    func showRecoveryWarning(_ text: String) {
        warning = text
        warningAwaitsRecovery = true
    }

    func extendWarning(with suffix: String, otherwise fallback: String) {
        let awaitsRecovery = warningAwaitsRecovery
        warning = (warning ?? fallback) + suffix
        warningAwaitsRecovery = awaitsRecovery
    }
}
