import AppKit
import SwiftUI

enum RGBHexColor {
    static func parse(_ text: String) -> NSColor? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        // UInt32(_:radix:) also accepts a sign, so "+FFFFF" would parse.
        guard digits.count == 6, digits.allSatisfy(\.isHexDigit),
              let value = UInt32(digits, radix: 16) else { return nil }
        return NSColor(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }

    static func format(_ color: NSColor) -> String {
        guard let color = color.usingColorSpace(.sRGB) else { return "#000000" }
        let red = Int((color.redComponent * 255).rounded())
        let green = Int((color.greenComponent * 255).rounded())
        let blue = Int((color.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", red, green, blue)
    }
}

struct HexColorInput: NSViewRepresentable {
    let color: NSColor
    let onCommit: (NSColor) -> Void

    func makeNSView(context: Context) -> HexColorTextField {
        HexColorTextField(color: color, onCommit: onCommit)
    }

    func updateNSView(_ field: HexColorTextField, context: Context) {
        field.onCommit = onCommit
        field.update(color: color)
    }
}

final class HexColorTextField: InsetTextField, NSTextFieldDelegate {
    var onCommit: (NSColor) -> Void
    private var committedColor: NSColor
    private var outsideClickMonitor: Any?

    init(color: NSColor, onCommit: @escaping (NSColor) -> Void) {
        committedColor = color
        self.onCommit = onCommit
        super.init(frame: .zero)
        delegate = self
        font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        placeholderString = "#RRGGBB"
        setAccessibilityLabel("Space color as a hexadecimal value")
        display(color)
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
        layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.8).cgColor
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        stopMonitoringOutsideClicks()
        layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.1).cgColor
        commit(text: stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard commandSelector == #selector(NSResponder.insertNewline(_:)) else { return false }
        commit(text: textView.string, editor: textView)
        window?.makeFirstResponder(nil)
        return true
    }

    func update(color: NSColor) {
        let formatted = RGBHexColor.format(color)
        guard formatted != RGBHexColor.format(committedColor) else { return }
        committedColor = color
        if currentEditor() == nil { display(color) }
    }

    private func monitorOutsideClicks() {
        guard outsideClickMonitor == nil, let window else { return }
        NotificationCenter.default.addObserver(
            self, selector: #selector(editingWindowResignedKey),
            name: NSWindow.didResignKeyNotification, object: window
        )
        outsideClickMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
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
        guard let parsed = RGBHexColor.parse(text) else {
            display(committedColor, editor: editor)
            return
        }
        let changed = RGBHexColor.format(parsed) != RGBHexColor.format(committedColor)
        committedColor = parsed
        display(parsed, editor: editor)
        if changed { onCommit(parsed) }
    }

    private func display(_ color: NSColor, editor: NSTextView? = nil) {
        let text = RGBHexColor.format(color)
        stringValue = text
        if let editor {
            editor.string = text
            editor.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
        }
    }
}
