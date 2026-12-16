import SwiftUI

struct AppRowLabel: View {
    let bundleIdentifier: String
    let title: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 10) {
            AppIcon(bundleIdentifier: bundleIdentifier, size: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}
