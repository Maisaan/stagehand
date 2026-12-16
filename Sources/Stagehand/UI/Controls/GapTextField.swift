import AppKit

final class GapTextField: InsetTextField, NSTextFieldDelegate {
    var onCommit: (Double) -> Void
    private let valueBounds: ClosedRange<Double>
    private var committedValue: Double
    private var outsideClickMonitor: Any?

    init(value: Double, bounds: ClosedRange<Double>, accessibilityLabel: String,
         onCommit: @escaping (Double) -> Void) {
        valueBounds = bounds
        committedValue = GapInput.clamped(value, to: valueBounds)
        self.onCommit = onCommit
        super.init(frame: .zero)
        delegate = self
        font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        alignment = .right
        setAccessibilityLabel(accessibilityLabel)
        displayValue(committedValue)
    }

    // periphery:ignore:parameters coder - AppKit requires this initializer; it is never used.
    required init?(coder: NSCoder) { return nil }

    isolated deinit {
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        NotificationCenter.default.removeObserver(self)
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { monitorOutsideClicks() }
        return accepted
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window { stopMonitoringOutsideClicks() }
        super.viewWillMove(toWindow: newWindow)
    }

    func controlTextDidBeginEditing(_ notification: Notification) {
        monitorOutsideClicks()
    }

    func update(value: Double) {
        let value = GapInput.clamped(value, to: valueBounds)
        guard value != committedValue else { return }
        committedValue = value
        displayValue(value, editor: currentEditor() as? NSTextView)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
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

    func controlTextDidEndEditing(_ notification: Notification) {
        stopMonitoringOutsideClicks()
        commit(text: stringValue)
    }

    private func monitorOutsideClicks() {
        guard outsideClickMonitor == nil, let window else { return }
        NotificationCenter.default.addObserver(
            self, selector: #selector(editingWindowResignedKey),
            name: NSWindow.didResignKeyNotification, object: window
        )
        outsideClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard let self, let window = self.window, self.currentEditor() != nil else { return event }
            let isInside = event.window === window
                && self.bounds.contains(self.convert(event.locationInWindow, from: nil))
            if !isInside { window.makeFirstResponder(nil) }
            return event
        }
    }

    private func stopMonitoringOutsideClicks() {
        guard let outsideClickMonitor else { return }
        NSEvent.removeMonitor(outsideClickMonitor)
        self.outsideClickMonitor = nil
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
    }

    @objc private func editingWindowResignedKey() {
        guard currentEditor() != nil else { return }
        window?.makeFirstResponder(nil)
    }

    private func commit(text: String, editor: NSTextView? = nil) {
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
        let text = GapInput.format(value)
        stringValue = text
        if let editor {
            editor.string = text
            editor.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
        }
    }
}
