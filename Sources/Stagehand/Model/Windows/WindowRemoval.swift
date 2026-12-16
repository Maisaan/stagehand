import Foundation
import StagehandCore
import StagehandPlatform

@discardableResult
func removeTerminatedApplication(
    pid: Int32,
    windows: inout [WindowRecord],
    state: inout WorkspaceState,
    restoration: inout WorkspaceRestoration,
    trackedWindowIDs: Set<String>
) -> Set<String> {
    removeWindows(ofApplication: pid, windows: &windows, state: &state, restoration: &restoration,
                  trackedWindowIDs: trackedWindowIDs, forgettingRemoved: true)
}

/// The app's windows leave the layout but stay tracked, so their memberships are
/// remembered for when it answers again.
func removeApplicationWindows(
    pid: Int32,
    windows: inout [WindowRecord],
    state: inout WorkspaceState,
    restoration: inout WorkspaceRestoration,
    trackedWindowIDs: Set<String>
) -> Set<String> {
    removeWindows(ofApplication: pid, windows: &windows, state: &state, restoration: &restoration,
                  trackedWindowIDs: trackedWindowIDs, forgettingRemoved: false)
}

private func removeWindows(
    ofApplication pid: Int32,
    windows: inout [WindowRecord],
    state: inout WorkspaceState,
    restoration: inout WorkspaceRestoration,
    trackedWindowIDs: Set<String>,
    forgettingRemoved: Bool
) -> Set<String> {
    let removedIDs = Set(windows.lazy.filter { $0.pid == pid }.map(\.id))
    guard !removedIDs.isEmpty else { return [] }
    windows.removeAll { removedIDs.contains($0.id) }
    restoration.reconcile(state: &state, windowIDs: windows.map(\.id),
                          trackedWindowIDs: forgettingRemoved ? trackedWindowIDs.subtracting(removedIDs) : trackedWindowIDs)
    return removedIDs
}

@discardableResult
func removeDestroyedWindow(
    windowID: String,
    windows: inout [WindowRecord],
    state: inout WorkspaceState,
    restoration: inout WorkspaceRestoration,
    trackedWindowIDs: Set<String>
) -> Bool {
    guard windows.contains(where: { $0.id == windowID }) else { return false }
    windows.removeAll { $0.id == windowID }
    restoration.reconcile(state: &state, windowIDs: windows.map(\.id),
                          trackedWindowIDs: trackedWindowIDs.subtracting([windowID]))
    return true
}

@discardableResult
func removeUnavailableWindow(
    windowID: String,
    windows: inout [WindowRecord],
    state: inout WorkspaceState,
    restoration: inout WorkspaceRestoration,
    trackedWindowIDs: Set<String>
) -> Bool {
    guard windows.contains(where: { $0.id == windowID }) else { return false }
    windows.removeAll { $0.id == windowID }
    restoration.reconcile(
        state: &state,
        windowIDs: windows.map(\.id),
        trackedWindowIDs: trackedWindowIDs
    )
    return true
}

@discardableResult
func restoreAvailableWindow(
    _ window: WindowRecord,
    windows: inout [WindowRecord],
    state: inout WorkspaceState,
    restoration: inout WorkspaceRestoration,
    trackedWindowIDs: Set<String>,
    initialWidthFractions: [String: Double] = [:]
) -> Bool {
    guard !windows.contains(where: { $0.id == window.id }) else { return false }
    windows.append(window)
    restoration.reconcile(
        state: &state,
        windowIDs: windows.map(\.id),
        trackedWindowIDs: trackedWindowIDs,
        initialWidthFractions: initialWidthFractions
    )
    return true
}
