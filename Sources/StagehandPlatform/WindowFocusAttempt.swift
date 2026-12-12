import Foundation
import ApplicationServices

/// Contains only process IDs, timing, AX return codes, and focus identity checks.
/// No window titles, text-field contents, or keyboard events are collected.
public struct WindowFocusReport: Codable, Equatable, Sendable {
    public enum Outcome: String, Codable, Sendable {
        case focused, timedOut, cancelled, unavailable
    }

    public struct Operation: Codable, Equatable, Sendable {
        public let name: String
        public let accessibilityStatus: Int32?
        public let accepted: Bool?

        init(_ name: String, accessibilityStatus: Int32? = nil, accepted: Bool? = nil) {
            self.name = name
            self.accessibilityStatus = accessibilityStatus
            self.accepted = accepted
        }
    }

    public struct Observation: Codable, Equatable, Sendable {
        public let frontmostPID: Int32?
        public let focusedApplicationPID: Int32?
        /// Accessibility statuses are nil when they were not read.
        public let focusedApplicationStatus: Int32?
        public let focusedWindowStatus: Int32?
        public let directFocusedWindowStatus: Int32?
        public let directTargetWindowMatches: Bool
        public let targetApplicationActive: Bool
        public let targetWindowMatches: Bool

        func confirmsFocus(targetPID: Int32) -> Bool {
            guard targetApplicationActive else { return false }
            if targetWindowMatches { return true }
            // Trust the target app's own focused window only when AppKit also
            // says that app is active and frontmost.
            return Self.readsTargetDirectly(focusedApplicationPID: focusedApplicationPID,
                                            focusedApplicationStatus: focusedApplicationStatus,
                                            focusedWindowStatus: focusedWindowStatus,
                                            targetPID: targetPID) &&
                frontmostPID == targetPID &&
                directFocusedWindowStatus == AXError.success.rawValue && directTargetWindowMatches
        }

        /// Whether the global AX read cannot say which window of the target app has
        /// focus, so the target app's own focused window is the evidence. Global AX
        /// can name another process while the target app is frontmost: Stagehand
        /// just after its Start menu closes, the previous app while activation
        /// settles, or a non-activating panel such as Raycast or Spotlight that
        /// holds the keyboard until it closes. A successful global read of the
        /// target app is never overridden.
        static func readsTargetDirectly(focusedApplicationPID: Int32?, focusedApplicationStatus: Int32?,
                                        focusedWindowStatus: Int32?, targetPID: Int32) -> Bool {
            if focusedApplicationStatus.map(isUnavailable) == true { return true }
            guard let focusedApplicationPID else { return false }
            return focusedApplicationPID != targetPID || focusedWindowStatus.map(isUnavailable) == true
        }

        static func isUnavailable(_ status: Int32) -> Bool {
            status == AXError.noValue.rawValue || status == AXError.cannotComplete.rawValue ||
                status == AXError.invalidUIElement.rawValue
        }
    }

    public struct NativeObservation: Codable, Equatable, Sendable {
        public let applicationActive: Bool
        public let windowKey: Bool
        public let frontmostPID: Int32?
    }

    public let targetPID: Int32?
    public let outcome: Outcome
    public let elapsedMilliseconds: Int
    public let operations: [Operation]
    public let initialObservation: Observation?
    public let observations: [Observation]
    public let nativeObservation: NativeObservation?

    init(targetPID: Int32?, outcome: Outcome, elapsedMilliseconds: Int, operations: [Operation],
         initialObservation: Observation?, observations: [Observation], nativeObservation: NativeObservation? = nil) {
        self.targetPID = targetPID
        self.outcome = outcome
        self.elapsedMilliseconds = elapsedMilliseconds
        self.operations = operations
        self.initialObservation = initialObservation
        self.observations = observations
        self.nativeObservation = nativeObservation
    }

    public var summary: String {
        let encoder = JSONEncoder()
        // Embedded in a JSONL log line; indentation only adds escaped bytes.
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self), let text = String(data: data, encoding: .utf8) else {
            return "Focus outcome: \(outcome.rawValue); elapsed: \(elapsedMilliseconds) ms"
        }
        return text
    }
}

struct WindowFocusResync: Equatable, Sendable {
    let resynced: Bool
    let operations: [WindowFocusReport.Operation]
}

/// The live driver performs AX calls; tests supply observed focus and a virtual clock.
@MainActor
protocol WindowFocusDriving {
    var targetPID: Int32 { get }
    var elapsedMilliseconds: Int { get }
    /// True after the target app let an Accessibility request time out.
    var targetUnresponsive: Bool { get }
    /// The app is marked as not answering: a request would land whenever it wakes.
    var targetNotAnswering: Bool { get }
    /// The target process exited or its window was destroyed during the attempt.
    var targetUnavailable: Bool { get }
    func prepare() async -> [WindowFocusReport.Operation]
    func requestFocus(attempt: Int) async -> [WindowFocusReport.Operation]
    func observe() async -> WindowFocusReport.Observation
    func resyncStuckActivation(lastObservation: WindowFocusReport.Observation) async -> WindowFocusResync
    func wait(milliseconds: Int) async throws
}

extension WindowFocusDriving {
    var targetNotAnswering: Bool { false }
    var targetUnavailable: Bool { false }
    func resyncStuckActivation(lastObservation: WindowFocusReport.Observation) async -> WindowFocusResync {
        WindowFocusResync(resynced: false, operations: [])
    }
}

@MainActor
enum WindowFocusAttempt {
    enum RecoveryDecision: String {
        case headlessLoginWindow, conflictingFocus
        case unknownFrontmost, ownApplication, securityAgent, visibleLoginWindow, unknownVisibility, noConflict

        var shouldActivate: Bool { self == .headlessLoginWindow || self == .conflictingFocus }
    }

    /// A target can still claim AXFrontmost behind a system dialog. Only a
    /// successful WindowServer read can establish that loginwindow is headless.
    nonisolated static func recoveryDecision(
        targetReportsAXFrontmost: Bool,
        frontmostPID: pid_t?,
        frontmostBundleIdentifier: String?,
        frontmostHasOnScreenWindow: Bool?,
        ownPID: pid_t
    ) -> RecoveryDecision {
        guard let frontmostPID, frontmostPID > 0, let frontmostBundleIdentifier else { return .unknownFrontmost }
        guard frontmostPID != ownPID else { return .ownApplication }
        switch frontmostBundleIdentifier {
        case "com.apple.SecurityAgent": return .securityAgent
        case "com.apple.loginwindow":
            guard let frontmostHasOnScreenWindow else { return .unknownVisibility }
            return frontmostHasOnScreenWindow ? .visibleLoginWindow : .headlessLoginWindow
        default: return targetReportsAXFrontmost ? .conflictingFocus : .noConflict
        }
    }

    static func run(driver: some WindowFocusDriving, recordDiagnostics: Bool = true) async -> WindowFocusReport {
        if Task.isCancelled {
            return WindowFocusReport(targetPID: driver.targetPID, outcome: .cancelled,
                                     elapsedMilliseconds: driver.elapsedMilliseconds,
                                     operations: [], initialObservation: nil, observations: [])
        }
        if driver.targetUnavailable {
            return WindowFocusReport(targetPID: driver.targetPID, outcome: .unavailable,
                                     elapsedMilliseconds: driver.elapsedMilliseconds,
                                     operations: [], initialObservation: nil, observations: [])
        }
        let initialObservation = recordDiagnostics ? await driver.observe() : nil
        if Task.isCancelled {
            return WindowFocusReport(targetPID: driver.targetPID, outcome: .cancelled,
                                     elapsedMilliseconds: driver.elapsedMilliseconds,
                                     operations: [], initialObservation: initialObservation, observations: [])
        }
        if driver.targetUnavailable {
            return WindowFocusReport(targetPID: driver.targetPID, outcome: .unavailable,
                                     elapsedMilliseconds: driver.elapsedMilliseconds,
                                     operations: [], initialObservation: initialObservation, observations: [])
        }
        let preparationOperations = await driver.prepare()
        var operations = recordDiagnostics ? preparationOperations : []
        var observations: [WindowFocusReport.Observation] = []
        if Task.isCancelled {
            return WindowFocusReport(targetPID: driver.targetPID, outcome: .cancelled,
                                     elapsedMilliseconds: driver.elapsedMilliseconds,
                                     operations: operations, initialObservation: initialObservation,
                                     observations: observations)
        }
        if driver.targetUnavailable {
            return WindowFocusReport(targetPID: driver.targetPID, outcome: .unavailable,
                                     elapsedMilliseconds: driver.elapsedMilliseconds,
                                     operations: operations, initialObservation: initialObservation,
                                     observations: observations)
        }
        // Most switches finish in the first 180 ms. Allow slow activation some
        // time without repeatedly sending AX setters, then extend only while
        // the target is active or AX itself is temporarily unavailable.
        let startElapsed = driver.elapsedMilliseconds
        let fastDeadline = startElapsed + 180
        let resyncAfter = startElapsed + WindowTuning.focusActivationResyncDelayMilliseconds
        var activationDeadline = startElapsed + WindowTuning.focusActivationDeadlineMilliseconds
        let recoveryDeadline = startElapsed + WindowTuning.focusRecoveryDeadlineMilliseconds
        var attempt = 0
        var outcome = WindowFocusReport.Outcome.timedOut
        var targetBecameActive = false
        var accessibilityUnavailable = false
        var activationResyncAttempted = false
        var finalObservationDue = false
        var lastRequestAt: Int?
        while true {
            if Task.isCancelled {
                outcome = .cancelled
                break
            }
            if driver.targetUnavailable {
                outcome = .unavailable
                break
            }
            if driver.targetNotAnswering { break }
            let elapsed = driver.elapsedMilliseconds
            // Each request to a busy app blocks the main thread until AX times out.
            // Once it stops answering, let activation finish before asking again.
            let awaitingBusyTarget = driver.targetUnresponsive && !targetBecameActive
            let shouldRequest = !awaitingBusyTarget && lastRequestAt.map {
                (elapsed < fastDeadline && !targetBecameActive) || elapsed - $0 >= 120
            } ?? !awaitingBusyTarget
            if !finalObservationDue && shouldRequest {
                let requestedOperations = await driver.requestFocus(attempt: attempt)
                if recordDiagnostics { operations.append(contentsOf: requestedOperations) }
                if Task.isCancelled {
                    outcome = .cancelled
                    break
                }
                if driver.targetUnavailable {
                    outcome = .unavailable
                    break
                }
                lastRequestAt = elapsed
                attempt += 1
            }
            let observation = await driver.observe()
            if recordDiagnostics { observations.append(observation) }
            if Task.isCancelled {
                outcome = .cancelled
                break
            }
            if driver.targetUnavailable {
                outcome = .unavailable
                break
            }
            if observation.confirmsFocus(targetPID: driver.targetPID) {
                outcome = .focused
                break
            }
            if observation.targetApplicationActive, observation.frontmostPID == driver.targetPID {
                targetBecameActive = true
            }
            if driver.targetUnresponsive ||
                observation.focusedApplicationStatus.map(WindowFocusReport.Observation.isUnavailable) == true ||
                observation.focusedWindowStatus.map(WindowFocusReport.Observation.isUnavailable) == true ||
                observation.directFocusedWindowStatus.map(WindowFocusReport.Observation.isUnavailable) == true {
                accessibilityUnavailable = true
            }
            if !activationResyncAttempted,
               !targetBecameActive,
               !observation.targetApplicationActive,
               !driver.targetUnresponsive,
               !driver.targetNotAnswering,
               !driver.targetUnavailable,
               driver.elapsedMilliseconds >= resyncAfter {
                activationResyncAttempted = true
                let resync = await driver.resyncStuckActivation(lastObservation: observation)
                if recordDiagnostics { operations.append(contentsOf: resync.operations) }
                if Task.isCancelled { outcome = .cancelled; break }
                if driver.targetUnavailable { outcome = .unavailable; break }
                if resync.resynced {
                    activationDeadline = min(
                        recoveryDeadline,
                        max(activationDeadline,
                            driver.elapsedMilliseconds + WindowTuning.focusActivationDeadlineMilliseconds)
                    )
                    lastRequestAt = nil
                    finalObservationDue = false
                    continue
                }
            }
            let currentDeadline = targetBecameActive || accessibilityUnavailable
                ? recoveryDeadline : activationDeadline
            if driver.elapsedMilliseconds >= currentDeadline {
                if finalObservationDue { break }
                finalObservationDue = true
            } else {
                finalObservationDue = false
            }
            do { try await driver.wait(milliseconds: driver.elapsedMilliseconds < fastDeadline ? 8 : 40) } catch {
                outcome = .cancelled
                break
            }
        }
        return WindowFocusReport(targetPID: driver.targetPID, outcome: outcome,
                                 elapsedMilliseconds: driver.elapsedMilliseconds,
                                 operations: operations, initialObservation: initialObservation,
                                 observations: observations)
    }
}
