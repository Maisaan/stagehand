import ApplicationServices
import Testing
@testable import StagehandPlatform

@Test func windowAvailabilityNotificationsHaveImmediateRoutes() {
    #expect(windowAvailabilityChange(for: kAXUIElementDestroyedNotification) == .destroyed)
    #expect(windowAvailabilityChange(for: kAXWindowMiniaturizedNotification) == .minimized)
    #expect(windowAvailabilityChange(for: kAXWindowDeminiaturizedNotification) == .restored)
    #expect(windowAvailabilityChange(for: kAXMovedNotification) == nil)
}

@Test func registrationRetriesOnlyTransientFailures() {
    var observation = ApplicationObservation()
    #expect(observation.register { name in
        switch name {
        case kAXWindowCreatedNotification: .cannotComplete
        case kAXFocusedWindowChangedNotification: .notificationAlreadyRegistered
        case kAXApplicationHiddenNotification: .notificationUnsupported
        default: .success
        }
    })
    var retried: [String] = []
    #expect(!observation.register { name in
        retried.append(name)
        return .success
    })
    #expect(retried == [kAXWindowCreatedNotification])
}

@Test func pendingSubscriptionsKeepRetryingAndCompletedSubscriptionsStayIdle() {
    var observation = ApplicationObservation()
    var calls = 0
    for _ in 0..<20 {
        _ = observation.register { _ in calls += 1; return .cannotComplete }
    }
    #expect(calls == 20 * ApplicationObservation.notifications.count)
    var complete = ApplicationObservation()
    _ = complete.register { _ in .success }
    #expect(!complete.register { _ in Issue.record("Completed subscriptions were retried"); return .success })
}

@Test func launchingAppSubscriptionsCanRecoverAfterTheOldRetryBudget() {
    var observation = ApplicationObservation()
    for _ in 0..<6 {
        _ = observation.register { _ in .cannotComplete }
    }
    var received: [String] = []
    #expect(!observation.register { name in
        received.append(name)
        return .success
    })
    #expect(received.count == ApplicationObservation.notifications.count)
    #expect(observation.pending.isEmpty)
}

@MainActor
@Test func windowObservationCompletionIgnoresStaleObserverOrElement() throws {
    let system = WindowSystem()
    let pid = getpid()
    let element = AXUIElementCreateApplication(pid)
    let otherElement = AXUIElementCreateSystemWide()
    var firstObserver: AXObserver?
    var secondObserver: AXObserver?
    let callback: AXObserverCallback = { _, _, _, _ in }
    #expect(AXObserverCreate(pid, callback, &firstObserver) == .success)
    #expect(AXObserverCreate(pid, callback, &secondObserver) == .success)
    let activeObserver = try #require(firstObserver)
    let staleObserver = try #require(secondObserver)

    let record = WindowRecord(id: "1:1", appName: "App", title: "W", bundleIdentifier: "test.app",
                              pid: pid, frame: CGRect(x: 0, y: 0, width: 200, height: 200), isResizable: true)
    system.started = true
    system.observers[pid] = activeObserver
    system.windows["1:1"] = WindowSystem.TrackedWindow(element: element, windowNumber: 1, record: record)
    system.windows["1:1"]?.observationInFlight = true

    system.completeWindowObservation(windowID: "1:1", element: otherElement, observer: activeObserver, pid: pid, complete: true)
    #expect(system.windows["1:1"]?.observationComplete == false)
    #expect(system.windows["1:1"]?.observationInFlight == true)

    system.completeWindowObservation(windowID: "1:1", element: element, observer: staleObserver, pid: pid, complete: true)
    #expect(system.windows["1:1"]?.observationComplete == false)
    #expect(system.windows["1:1"]?.observationInFlight == false)

    system.windows["1:1"]?.observationInFlight = true
    system.completeWindowObservation(windowID: "1:1", element: element, observer: activeObserver, pid: pid, complete: true)
    #expect(system.windows["1:1"]?.observationComplete == true)
    #expect(system.windows["1:1"]?.observationInFlight == false)
    system.observers.removeAll()
    system.started = false
}
