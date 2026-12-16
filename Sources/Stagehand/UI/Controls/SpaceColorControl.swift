import SwiftUI

struct SpaceColorControl: View {
    @ObservedObject var model: StagehandModel
    let spaceIndex: Int
    let pickerTitle: String

    var body: some View {
        HStack(spacing: 8) {
            HexColorInput(color: model.focusBorderColor(forSpace: spaceIndex)) { color in
                model.setFocusBorderColor(color, forSpace: spaceIndex)
            }
            .id(spaceIndex)
            .frame(width: 104, height: TextInputMetrics.height)
            SpaceColorPicker(
                pickerTitle,
                model: model,
                spaceIndex: spaceIndex,
                color: model.focusBorderColor(forSpace: spaceIndex)
            )
            .id(spaceIndex)
        }
    }
}
