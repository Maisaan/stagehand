import AppKit

public struct AttachedSheetInfo: Equatable, Sendable {
    public let frame: CGRect
    public let windowNumber: CGWindowID?
    public let avoidsOverlay: Bool

    public init(frame: CGRect, windowNumber: CGWindowID? = nil, avoidsOverlay: Bool = false) {
        self.frame = frame
        self.windowNumber = windowNumber
        self.avoidsOverlay = avoidsOverlay
    }
}

@MainActor
public protocol WindowManaging: AnyObject {
    var onChange: (() -> Void)? { get set }
    var onWindowCreated: (() -> Void)? { get set }
    var onFrameChange: ((String, CGRect) -> Void)? { get set }
    var onSheetChange: ((String) -> Void)? { get set }
    var onFocusedWindowChange: ((String) -> Void)? { get set }
    var wantsObservedFocus: (() -> Bool)? { get set }
    var windowWantingFrameChanges: (() -> String?)? { get set }
    var wantsInventory: (() -> Bool)? { get set }
    var onTitleChange: ((String, String) -> Void)? { get set }
    var onApplicationTerminated: ((pid_t) -> Void)? { get set }
    var onWindowDestroyed: ((String) -> Void)? { get set }
    var onWindowMiniaturized: ((String) -> Void)? { get set }
    var onWindowDeminiaturized: ((String) -> Void)? { get set }
    var onNativeDesktopChange: (() -> Void)? { get set }
    var onScreenParametersChange: (() -> Void)? { get set }
    var onAccessoryActivation: ((pid_t) -> Void)? { get set }
    var onApplicationResponsivenessChange: ((pid_t, ApplicationResponsiveness.Change, Duration) -> Void)? { get set }

    var isAccessibilityTrusted: Bool { get }
    var focusDiagnosticsEnabled: Bool { get set }
    var lastFocusReport: WindowFocusReport? { get }
    var lastObservedFocusedWindowID: String? { get }
    var trackedWindowIDs: Set<String> { get }
    var hasPendingRecovery: Bool { get }
    var pendingRecoveryWindowIDs: Set<String> { get }
    func recoveryPID(windowID: String) -> pid_t?
    func isApplicationNotAnswering(pid: pid_t) -> Bool

    @discardableResult func registerOwnWindow(window: NSWindow) -> String
    func requestAccessibilityPermission()
    func recoverInterruptedSession() -> Bool
    @discardableResult func start() -> [WindowRecord]
    func stop(windowsReachable: Bool)
    func takeParkingStatistics() -> [String: String]
    func scanWindows() -> [WindowRecord]
    func scanWindowsOffMain() async -> [WindowRecord]?
    func record(windowID: String) -> WindowRecord?

    func frame(windowID: String) -> CGRect?
    func framesOffMain(_ windowIDs: [String]) async -> [String: CGRect]
    func observedFrame(windowID: String) -> CGRect?
    func observedFramesOffMain(_ windowIDs: [String]) async -> [String: CGRect]
    func attachedSheet(windowID: String, over frame: CGRect) -> AttachedSheetInfo?
    func isDialog(windowID: String) -> Bool
    func windowNumber(for windowID: String) -> CGWindowID?
    func isParked(windowID: String) -> Bool
    func beginLayout()
    func endLayout()
    func unavailability(windowID: String) -> WindowUnavailability?
    @discardableResult func setPosition(windowID: String, position: CGPoint) -> Bool
    @discardableResult func setMotionPosition(windowID: String, position: CGPoint) -> Bool
    func finishMotionWrites() async
    func raiseWithoutActivating(windowID: String)
    func motionWriteStatistics(reset: Bool, focusedWindowID: String?) -> [String: String]
    func motionWriteSummary(reset: Bool) -> MotionWriteSummary
    @discardableResult func setFrame(windowID: String, frame: CGRect) -> Bool
    @discardableResult func park(windowID: String, bounds: CGRect?, preferredSide: WindowParkingSide?,
                                 remnantWidth: CGFloat) -> Bool

    func focusedWindowID() -> String?
    func focusedWindowIDOffMain() async -> String?
    func mayHoldFocus(windowID: String) -> Bool
    func focus(windowID: String) async -> Bool
    func centerCompanionPanel(pid: pid_t, over anchor: CGRect, within bounds: CGRect)
}

extension WindowSystem: WindowManaging {}
