import SwiftUI

struct SpaceTintedSelection: View {
    let color: Color

    var body: some View {
        RoundedRectangle(cornerRadius: 10)
            .fill(color.opacity(0.25))
            .overlay { RoundedRectangle(cornerRadius: 10).stroke(color.opacity(0.8), lineWidth: 1) }
    }
}
