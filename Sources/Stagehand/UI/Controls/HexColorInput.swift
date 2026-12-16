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

final class HexColorTextField: CommittingTextField {
    var onCommit: (NSColor) -> Void
    private var committedColor: NSColor

    init(color: NSColor, onCommit: @escaping (NSColor) -> Void) {
        committedColor = color
        self.onCommit = onCommit
        super.init(frame: .zero)
        font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        placeholderString = "#RRGGBB"
        setAccessibilityLabel("Space color as a hexadecimal value")
        display(color)
    }

    override func controlTextDidBeginEditing(_ notification: Notification) {
        super.controlTextDidBeginEditing(notification)
        layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.8).cgColor
    }

    override func controlTextDidEndEditing(_ notification: Notification) {
        stopMonitoringOutsideClicks()
        layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.1).cgColor
        commit(text: stringValue)
    }

    override func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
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

    override func commit(text: String, editor: NSTextView? = nil) {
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
        show(RGBHexColor.format(color), editor: editor)
    }
}
