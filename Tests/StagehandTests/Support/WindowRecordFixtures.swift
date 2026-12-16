import CoreGraphics
import Foundation
import StagehandCore
@testable import Stagehand
@testable import StagehandPlatform

func record(_ id: String, app: String? = nil, pid: Int32 = 1, title: String = "") -> WindowRecord {
    let app = app ?? id
    return WindowRecord(id: id, appName: app, title: title, bundleIdentifier: "test.\(app)", pid: pid,
                        frame: CGRect(x: 0, y: 0, width: 100, height: 100), isResizable: true)
}

func quit(_ records: [WindowRecord], pid: Int32, windows: inout [WindowRecord],
          state: inout WorkspaceState, restoration: inout WorkspaceRestoration,
          places: inout RelaunchPlaces, heights: [String: CGFloat] = [:], at time: Date) {
    for window in records {
        let before = state
        _ = removeDestroyedWindow(windowID: window.id, windows: &windows, state: &state,
                                  restoration: &restoration,
                                  trackedWindowIDs: Set(windows.map(\.id)).subtracting([window.id]))
        places.windowsLeft([window], layout: before, preferredHeights: heights, at: time)
    }
    places.applicationTerminated(pid: pid, at: time)
}
