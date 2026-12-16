import AppKit
@preconcurrency import ApplicationServices

public enum WindowTuning {
    public static let accessibilityMessagingTimeoutSeconds: Float = 0.1
    public static let applicationInventoryPollSeconds: Int = 2
    public static let applicationInventoryMaxPollSeconds: Int = 10
    public static let observationRetryDelaysMilliseconds = [100, 200, 400, 800, 1600, 3200, 5000, 10_000, 20_000, 30_000]
    public static let restoreRetryDelaysMilliseconds = [50, 100]
    public static let createdWindowVisibilityWait: Duration = .seconds(2)
    public static let createdWindowVisibilityPoll: Duration = .milliseconds(50)
    public static let launchDiscoveryDelays: [Duration] = [
        .milliseconds(100), .milliseconds(250), .milliseconds(500),
        .seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(15)
    ]
    public static let nativeFocusDeadlineMilliseconds = 180
    public static let nativeFocusPollMilliseconds = 8
    public static let focusActivationDeadlineMilliseconds = 600
    public static let focusRecoveryDeadlineMilliseconds = 1_500
    static let focusFastPhaseMilliseconds = 180
    static let focusFastPollMilliseconds = 8
    static let focusPollMilliseconds = 40
    static let focusRequestRepeatMilliseconds = 120
    static let focusRestoreRetryMilliseconds = 40
    public static let focusActivationResyncDelayMilliseconds = 120
    public static let focusResyncBounceDeadlineMilliseconds = 80
    public static let parkedRemnantWidth: CGFloat = 64
    public static let maximumParkedRemnantWidth: CGFloat = 600
    public static let plausibleCoordinateBound: CGFloat = 100_000
    public static let deferredRecoveryPollSeconds: Int = 5
}
