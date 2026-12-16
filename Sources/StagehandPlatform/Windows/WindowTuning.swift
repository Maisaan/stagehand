import AppKit
@preconcurrency import ApplicationServices

/// Timing and geometry constants shared by the window system. Values are the
/// ones the code has always used; they live here so a change to one is deliberate
/// and visible rather than buried in a call site.
public enum WindowTuning {
    /// How long a single Accessibility request to the system-wide element may wait.
    public static let accessibilityMessagingTimeoutSeconds: Float = 0.1
    /// Cadence of the CGWindowList poll that notices apps and windows AX did not report.
    /// The poll doubles its wait while nothing changes, up to the maximum.
    public static let applicationInventoryPollSeconds: Int = 2
    public static let applicationInventoryMaxPollSeconds: Int = 10
    /// Delays between AXObserverAddNotification retries for an app answering
    /// .cannotComplete; the last value repeats while the app runs.
    public static let observationRetryDelaysMilliseconds = [100, 200, 400, 800, 1600, 3200, 5000, 10_000, 20_000, 30_000]
    /// Waits before each further restoreAll attempt for a window that failed to restore.
    public static let restoreRetryDelaysMilliseconds = [50, 100]
    /// How long a window AX reported as created may take to reach the on-screen window
    /// list, and how often the list is read meanwhile.
    public static let createdWindowVisibilityWait: Duration = .seconds(2)
    public static let createdWindowVisibilityPoll: Duration = .milliseconds(50)
    /// Rechecks after an app launches or activates before a usable window appears.
    public static let launchDiscoveryDelays: [Duration] = [
        .milliseconds(100), .milliseconds(250), .milliseconds(500),
        .seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(15)
    ]
    /// How long a native (Stagehand-owned) window may take to become key after activation.
    public static let nativeFocusDeadlineMilliseconds = 180
    /// Poll interval while waiting for a native window to become key.
    public static let nativeFocusPollMilliseconds = 8
    /// After the target app is active, how long its exact window may take to own focus
    /// before the attempt reports a timeout.
    public static let focusActivationDeadlineMilliseconds = 600
    /// Upper bound on one focus attempt, including recovery of a refused activation.
    public static let focusRecoveryDeadlineMilliseconds = 1_500
    /// The first part of a focus attempt, in which focus requests repeat on every poll
    /// and polls are short; most switches finish within it.
    static let focusFastPhaseMilliseconds = 180
    static let focusFastPollMilliseconds = 8
    static let focusPollMilliseconds = 40
    /// After the fast phase, the least time between two focus requests.
    static let focusRequestRepeatMilliseconds = 120
    /// Wait between unparking attempts before a focus attempt.
    static let focusRestoreRetryMilliseconds = 40
    /// Wait time while a responsive target remains inactive before checking for a
    /// WindowServer/LaunchServices split-brain and attempting one resync bounce.
    public static let focusActivationResyncDelayMilliseconds = 120
    /// Upper bound waiting for Stagehand's own activation to settle during a
    /// split-brain resync before re-activating the target.
    public static let focusResyncBounceDeadlineMilliseconds = 80
    /// The widest strip of a parked window that may stay on the screen it was parked from.
    public static let parkedRemnantWidth: CGFloat = 64
    /// The widest strip a user may allow for an app that clamps its windows onscreen.
    public static let maximumParkedRemnantWidth: CGFloat = 600
    /// A journaled coordinate or size beyond this is treated as corrupt rather than restored.
    public static let plausibleCoordinateBound: CGFloat = 100_000
    /// Cadence of the poll that writes a deferred recovery frame once its window
    /// is no longer minimized. Runs only while such records exist, even when stopped.
    public static let deferredRecoveryPollSeconds: Int = 5
}
