import AppKit
import Testing
@testable import Stagehand

@MainActor
@Test func gapFieldCommitsReturnAndArrowStepsWithinItsBounds() {
    var committed: [Double] = []
    let field = GapTextField(value: 8, bounds: 0...40, accessibilityLabel: "Gap") { committed.append($0) }
    let editor = NSTextView()

    editor.string = "12"
    #expect(field.control(field, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
    #expect(field.control(field, textView: editor, doCommandBy: #selector(NSResponder.moveUpAndModifySelection(_:))))
    editor.string = "50"
    #expect(field.control(field, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
    #expect(!field.control(field, textView: editor, doCommandBy: #selector(NSResponder.insertTab(_:))))

    #expect(committed == [12, 22, 40])
    #expect(field.stringValue == GapInput.format(40))
}

@MainActor
@Test func hexFieldCommitsWhenEditingEndsAndRestoresInvalidText() {
    var committed: [String] = []
    let field = HexColorTextField(color: .black) { committed.append(RGBHexColor.format($0)) }

    field.stringValue = "#FF8000"
    field.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification))
    field.stringValue = "nope"
    field.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification))

    #expect(committed == ["#FF8000"])
    #expect(field.stringValue == "#FF8000")
}
