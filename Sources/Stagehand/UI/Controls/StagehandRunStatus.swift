import SwiftUI

struct StagehandRunStatus {
    let title: String
    let color: Color

    init(isRunning: Bool, isSuspended: Bool) {
        title = isSuspended ? "Waiting for managed desktop" : isRunning ? "Running" : "Paused"
        color = isSuspended ? .orange : isRunning ? .green : .secondary
    }
}
