import SwiftUI

struct GapSlider: View {
    @Binding var value: Double
    let bounds: ClosedRange<Double>
    let accessibilityLabel: String
    let editingEnded: (Double) -> Void

    var body: some View {
        Slider(value: Binding(get: { value }, set: { value = $0.rounded() }), in: bounds) { editing in
            if !editing { editingEnded(value) }
        }
        .accessibilityLabel(accessibilityLabel)
    }
}
