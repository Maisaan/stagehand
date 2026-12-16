import SwiftUI

struct StatusLabel: View {
    let title: String
    let color: Color

    init(title: String, color: Color) {
        self.title = title
        self.color = color
    }

    init(_ status: StagehandRunStatus) {
        self.init(title: status.title, color: status.color)
    }

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(title)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}
