import AppKit

final class GapTextField: CommittingTextField {
    var onCommit: (Double) -> Void
    private let valueBounds: ClosedRange<Double>
    private var committedValue: Double

    init(value: Double, bounds: ClosedRange<Double>, accessibilityLabel: String,
         onCommit: @escaping (Double) -> Void) {
        valueBounds = bounds
        committedValue = GapInput.clamped(value, to: valueBounds)
        self.onCommit = onCommit
        super.init(frame: .zero)
        font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        alignment = .right
        setAccessibilityLabel(accessibilityLabel)
        displayValue(committedValue)
    }

    func update(value: Double) {
        let value = GapInput.clamped(value, to: valueBounds)
        guard value != committedValue else { return }
        committedValue = value
        displayValue(value, editor: currentEditor() as? NSTextView)
    }

    override func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)),
             #selector(NSResponder.moveUpAndModifySelection(_:)), #selector(NSResponder.moveDownAndModifySelection(_:)):
            let shiftedCommand = commandSelector == #selector(NSResponder.moveUpAndModifySelection(_:))
                || commandSelector == #selector(NSResponder.moveDownAndModifySelection(_:))
            let step: Double = shiftedCommand || NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? 10 : 1
            let upward = commandSelector == #selector(NSResponder.moveUp(_:))
                || commandSelector == #selector(NSResponder.moveUpAndModifySelection(_:))
            let direction: Double = upward ? 1 : -1
            let current = GapInput.parse(textView.string) ?? committedValue
            commit(value: current + direction * step, editor: textView)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            commit(text: textView.string, editor: textView)
            return true
        default:
            return false
        }
    }

    override func commit(text: String, editor: NSTextView? = nil) {
        guard let value = GapInput.parse(text) else {
            displayValue(committedValue, editor: editor)
            return
        }
        commit(value: value, editor: editor)
    }

    private func commit(value: Double, editor: NSTextView?) {
        let value = GapInput.clamped(value, to: valueBounds)
        let changed = value != committedValue
        committedValue = value
        displayValue(value, editor: editor)
        if changed { onCommit(value) }
    }

    private func displayValue(_ value: Double, editor: NSTextView? = nil) {
        show(GapInput.format(value), editor: editor)
    }
}
