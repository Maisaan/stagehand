import SwiftUI

struct DisclosureCaret: View {
    let isExpanded: Bool

    var body: some View {
        PhosphorIcon(.caretRight)
            .frame(width: 11, height: 11)
            .rotationEffect(.degrees(isExpanded ? 90 : 0))
    }
}
