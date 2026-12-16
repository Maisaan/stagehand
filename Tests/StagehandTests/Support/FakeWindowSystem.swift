import AppKit
import StagehandCore
@testable import Stagehand
@testable import StagehandPlatform
import StagehandTestSupport

/// In-memory windows that follow `WindowSystem`'s contracts: logical frames while
/// parked, refusals for minimized windows, and original frames restored on stop.
@MainActor
final class FakeWindowSystem: WindowManaging {
    struct Window {
        var record: WindowRecord
        var frame: CGRect
        var original: CGRect
        var restoreFrame: CGRect?
        var minimized = false
    }

    var onChange: (() -> Void)?
    var onWindowCreated: (() -> Void)?
    var onFrameChange: ((String, CGRect) -> Void)?
    var onSheetChange: ((String) -> Void)?
    var onFocusedWindowChange: ((String) -> Void)?
    var wantsObservedFocus: (() -> Bool)?
    var wantsFrameChange: (() -> Bool)?
    var wantsInventory: (() -> Bool)?
    var onTitleChange: ((String, String) -> Void)?
    var onApplicationTerminated: ((pid_t) -> Void)?
    var onWindowDestroyed: ((String) -> Void)?
    var onWindowMiniaturized: ((String) -> Void)?
    var onWindowDeminiaturized: ((String) -> Void)?
    var onNativeDesktopChange: (() -> Void)?
    var onScreenParametersChange: (() -> Void)?
    var onAccessoryActivation: ((pid_t) -> Void)?
    var onApplicationResponsivenessChange: ((pid_t, ApplicationResponsiveness.Change, Duration) -> Void)?
    var companionPanelRequests: [(pid: pid_t, anchor: CGRect, bounds: CGRect)] = []
    func centerCompanionPanel(pid: pid_t, over anchor: CGRect, within bounds: CGRect) {
        companionPanelRequests.append((pid, anchor, bounds))
    }

    var isAccessibilityTrusted = true
    var focusDiagnosticsEnabled = false
    var lastFocusReport: WindowFocusReport? { nil }
    var lastObservedFocusedWindowID: String? { focused }
    var hasPendingRecovery = false
    var pendingRecoveryWindowIDs: Set<String> = []
    var recoveryPIDs: [String: pid_t] = [:]
    var notAnsweringPIDs: Set<pid_t> = []
    func recoveryPID(windowID: String) -> pid_t? { recoveryPIDs[windowID] }
    func isApplicationNotAnswering(pid: pid_t) -> Bool { notAnsweringPIDs.contains(pid) }
    private(set) var windows: [String: Window] = [:]
    private(set) var focused: String?
    private(set) var started = false
    /// Live windows that refuse focus, like an app blocked by a modal dialog.
    var refusesFocus: Set<String> = []
    /// How long every focus takes, like a busy app letting AX requests time out.
    var focusDelayMilliseconds = 0
    private(set) var focusRequestsInFlight = 0

    var trackedWindowIDs: Set<String> { Set(windows.keys) }

    @discardableResult
    func addWindow(_ id: String, pid: Int32, frame: CGRect, bundleIdentifier: String? = nil) -> WindowRecord {
        let record = WindowRecord(id: id, appName: "App \(pid)", title: id,
                                  bundleIdentifier: bundleIdentifier ?? "test.app\(pid)",
                                  pid: pid, frame: frame, isResizable: true)
        windows[id] = Window(record: record, frame: frame, original: frame)
        return record
    }

    func setFocus(_ id: String) { focused = id }
    func clearFocus() { focused = nil }

    /// Minimizes without the AX notification some apps never post.
    func minimizeSilently(_ id: String) {
        windows[id]?.minimized = true
        if focused == id { focused = nil }
    }

    func minimize(_ id: String) {
        minimizeSilently(id)
        onWindowMiniaturized?(id)
    }

    /// macOS focuses a window it restores from the Dock. Without the notification,
    /// only the next scan finds the window, possibly before focus is reported.
    func restoreFromDock(_ id: String, notify: Bool = true, focus: Bool = false) {
        windows[id]?.minimized = false
        if focus { focused = id }
        if notify { onWindowDeminiaturized?(id) } else { onChange?() }
    }

    /// The app quits after its windows reported their destruction, as most do.
    func terminate(pid: Int32) {
        for id in windows.keys where windows[id]?.record.pid == pid { close(id) }
        onApplicationTerminated?(pid)
    }

    func close(_ id: String) {
        windows.removeValue(forKey: id)
        if focused == id { focused = nil }
        onWindowDestroyed?(id)
    }

    func registerOwnWindow(window: NSWindow) -> String { "native" }
    func requestAccessibilityPermission() {}
    /// Pending recovery clears on the next attempt once the windows can be reached again.
    var recoveryReachable = false
    private(set) var recoveryAttempts = 0
    func recoverInterruptedSession() -> Bool {
        recoveryAttempts += 1
        let interrupted = hasPendingRecovery
        if recoveryReachable {
            hasPendingRecovery = false
            pendingRecoveryWindowIDs.removeAll()
        }
        return interrupted
    }

    func start() -> [WindowRecord] {
        started = true
        return scanWindows()
    }

    func takeParkingStatistics() -> [String: String] { [:] }
    private(set) var stopsWhileAway = 0
    func stop(windowsReachable: Bool) {
        if !windowsReachable { stopsWhileAway += 1 }
        started = false
        for id in windows.keys {
            windows[id]?.restoreFrame = nil
            if let original = windows[id]?.original { windows[id]?.frame = original }
        }
    }

    /// Scans report each window's current frame instead of the frame it was added
    /// with, so a frame the user changed reaches the model as a real scan's would.
    var scansReportLiveFrames = false

    func scanWindows() -> [WindowRecord] {
        windows.values.filter { !$0.minimized }.map { window in
            guard scansReportLiveFrames else { return window.record }
            let record = window.record
            return WindowRecord(id: record.id, appName: record.appName, title: record.title,
                                bundleIdentifier: record.bundleIdentifier, pid: record.pid,
                                frame: window.frame, isResizable: record.isResizable)
        }.sorted { $0.id < $1.id }
    }

    /// Off-main scans that report windows changed during their read.
    var staleScansRemaining = 0
    private(set) var offMainScans = 0

    /// Runs inside an off-main scan, as a notification arriving during the read would.
    var duringOffMainScan: (() -> Void)?

    func scanWindowsOffMain() async -> [WindowRecord]? {
        offMainScans += 1
        if let hook = duringOffMainScan {
            duringOffMainScan = nil
            hook()
        }
        await Task.yield()
        guard staleScansRemaining == 0 else {
            staleScansRemaining -= 1
            return nil
        }
        return scanWindows()
    }

    func record(windowID: String) -> WindowRecord? { windows[windowID]?.record }

    /// Frame reads since the last reset that asked the app. Each stands for a
    /// synchronous AX round trip on the main thread.
    private(set) var frameReads = 0
    private(set) var observedFrameReads = 0
    func resetReadCounts() {
        frameReads = 0
        observedFrameReads = 0
        focusReads = 0
    }

    func frame(windowID: String) -> CGRect? {
        guard let window = windows[windowID] else { return nil }
        // A parked window answers from its logical frame, as WindowSystem does, without asking the app.
        if let restoreFrame = window.restoreFrame { return restoreFrame }
        frameReads += 1
        return window.frame
    }

    /// While set, off-main frame reads are taken when asked but answer only at
    /// releaseHeldFrameReads(), like a busy app replying at the messaging timeout.
    var holdsFrameReadsOffMain = false
    private var heldFrameReads: [CheckedContinuation<Void, Never>] = []
    var heldFrameReadCount: Int { heldFrameReads.count }
    private(set) var frameReadsOffMain: [[String]] = []

    func releaseHeldFrameReads() {
        let held = heldFrameReads
        heldFrameReads.removeAll()
        for read in held { read.resume() }
    }

    func framesOffMain(_ windowIDs: [String]) async -> [String: CGRect] {
        frameReadsOffMain.append(windowIDs)
        var frames: [String: CGRect] = [:]
        for windowID in windowIDs {
            if let frame = frame(windowID: windowID) { frames[windowID] = frame }
        }
        if holdsFrameReadsOffMain {
            await withCheckedContinuation { heldFrameReads.append($0) }
        }
        return frames
    }

    func observedFrame(windowID: String) -> CGRect? {
        observedFrameReads += 1
        guard !unreadableFrames.contains(windowID) else { return nil }
        return windows[windowID]?.frame
    }
    /// Attached sheets by owner, placed relative to the owner's origin.
    var sheets: [String: CGRect] = [:]
    var sheetAvoidsOverlay: Set<String> = []
    var dialogs: Set<String> = []
    func attachedSheet(windowID: String, over frame: CGRect) -> AttachedSheetInfo? {
        sheets[windowID].map {
            AttachedSheetInfo(
                frame: $0.offsetBy(dx: frame.minX, dy: frame.minY),
                avoidsOverlay: sheetAvoidsOverlay.contains(windowID)
            )
        }
    }
    func isDialog(windowID: String) -> Bool { dialogs.contains(windowID) }
    func windowNumber(for windowID: String) -> CGWindowID? { nil }
    func isParked(windowID: String) -> Bool { windows[windowID]?.restoreFrame != nil }
    private(set) var layoutDepth = 0
    private(set) var layoutsBegun = 0
    func beginLayout() {
        layoutDepth += 1
        layoutsBegun += 1
    }
    func endLayout() { layoutDepth -= 1 }

    func unavailability(windowID: String) -> WindowUnavailability? {
        guard let window = windows[windowID] else { return .closed }
        if notAnsweringPIDs.contains(window.record.pid) { return .notResponding }
        return window.minimized ? .minimized : nil
    }

    func setPosition(windowID: String, position: CGPoint) -> Bool {
        guard let window = windows[windowID], !window.minimized, window.restoreFrame == nil else { return false }
        windows[windowID]?.frame.origin = position
        return true
    }

    /// Position writes made by ribbon motion; none means nothing slid.
    private(set) var motionPositionWrites = 0
    var motionFrames: [String: [CGRect]] = [:]
    /// Motion writes since the last summary reset, each answered at once: acknowledged when
    /// the window moved, failed otherwise.
    private var motionSummary = MotionWriteSummary()
    func setMotionPosition(windowID: String, position: CGPoint) -> Bool {
        motionPositionWrites += 1
        if let size = windows[windowID]?.frame.size {
            motionFrames[windowID, default: []].append(CGRect(origin: position, size: size))
        }
        let moved = setPosition(windowID: windowID, position: position)
        motionSummary.requested += 1
        motionSummary.sent += 1
        motionSummary.record(moved ? .success : .failure, windowID: windowID,
                             finished: ProcessInfo.processInfo.systemUptime)
        return moved
    }

    func motionWriteSummary(reset: Bool) -> MotionWriteSummary {
        defer { if reset { motionSummary = MotionWriteSummary() } }
        return motionSummary
    }

    func finishMotionWrites() async {}

    private(set) var raisedWithoutActivating: [String] = []
    func raiseWithoutActivating(windowID: String) { raisedWithoutActivating.append(windowID) }

    func motionWriteStatistics(reset: Bool, focusedWindowID: String?) -> [String: String] { [:] }

    /// Windows whose frame writes are refused, and whose frames cannot be read back,
    /// like a closing window or one whose app is not answering.
    var refusesFrames: Set<String> = []
    var unreadableFrames: Set<String> = []
    private(set) var setFrameCalls: [String] = []
    var setFrameWrites: [(windowID: String, frame: CGRect)] = []

    /// Sizes apps refuse to go below; a smaller write takes the minimum instead and
    /// reports the refusal, as WindowSystem's verified write does.
    var minimumSizes: [String: CGSize] = [:]
    private(set) var clampedFrameWrites: [String] = []

    func setFrame(windowID: String, frame: CGRect) -> Bool {
        setFrameCalls.append(windowID)
        setFrameWrites.append((windowID, frame))
        guard let window = windows[windowID], !window.minimized, !refusesFrames.contains(windowID) else { return false }
        var accepted = frame
        if let minimum = minimumSizes[windowID] {
            accepted.size.width = max(accepted.width, minimum.width)
            accepted.size.height = max(accepted.height, minimum.height)
        }
        windows[windowID]?.restoreFrame = nil
        windows[windowID]?.frame = accepted
        guard accepted == frame else {
            clampedFrameWrites.append(windowID)
            return false
        }
        return true
    }

    /// The user resized or moved a window directly, as a title-bar drag does.
    func userSetFrame(_ id: String, _ frame: CGRect) {
        windows[id]?.frame = frame
    }

    var parkRemnantWidths: [String: CGFloat] = [:]
    struct ParkRequest: Equatable {
        let windowID: String
        let bounds: CGRect?
        let side: WindowParkingSide?
    }
    var parkRequests: [ParkRequest] = []

    func park(windowID: String, bounds: CGRect?, preferredSide: WindowParkingSide?, remnantWidth: CGFloat) -> Bool {
        parkRequests.append(ParkRequest(windowID: windowID, bounds: bounds, side: preferredSide))
        guard let window = windows[windowID], !window.minimized else { return false }
        parkRemnantWidths[windowID] = remnantWidth
        if window.restoreFrame == nil { windows[windowID]?.restoreFrame = window.frame }
        windows[windowID]?.frame.origin.x = preferredSide == .left ? -window.frame.width + 1 : 100_000
        return true
    }

    /// Focus reads since the last reset; each is a synchronous AX round trip to the focused app.
    private(set) var focusReads = 0

    func focusedWindowIDOffMain() async -> String? { focusedWindowID() }

    func focusedWindowID() -> String? {
        focusReads += 1
        return focused
    }

    /// The focused window's app is the frontmost app.
    func mayHoldFocus(windowID: String) -> Bool {
        guard let pid = windows[windowID]?.record.pid, let focused else { return false }
        return windows[focused]?.record.pid == pid
    }

    func focus(windowID: String) async -> Bool {
        focusRequestsInFlight += 1
        defer { focusRequestsInFlight -= 1 }
        if focusDelayMilliseconds > 0 {
            try? await Task.sleep(for: .milliseconds(focusDelayMilliseconds))
        }
        guard let window = windows[windowID], !window.minimized, !refusesFocus.contains(windowID) else {
            return false
        }
        windows[windowID]?.restoreFrame = nil
        focused = windowID
        return true
    }
}
