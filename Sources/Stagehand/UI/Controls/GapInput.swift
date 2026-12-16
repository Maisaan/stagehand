import AppKit
import SwiftUI

struct GapInput: NSViewRepresentable {
    static let tileGapBounds: ClosedRange<Double> = -200...40
    static let paneGapBounds: ClosedRange<Double> = 0...40

    static func clamped(_ value: Double, to bounds: ClosedRange<Double> = tileGapBounds) -> Double {
        guard value.isFinite else { return 8 }
        return min(max(value, bounds.lowerBound), bounds.upperBound)
    }

    /// Accepts the period and the current locale's decimal separator, so "2,5" is
    /// 2.5 where the keyboard produces a comma. Grouping separators are rejected
    /// rather than silently dropped.
    nonisolated static func parse(_ text: String, locale: Locale = .autoupdatingCurrent) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let value = Double(trimmed) ?? formatter(locale: locale).number(from: trimmed)?.doubleValue
        guard let value, value.isFinite else { return nil }
        return value
    }

    nonisolated static func format(_ value: Double, locale: Locale = .autoupdatingCurrent) -> String {
        formatter(locale: locale).string(from: NSNumber(value: value)) ?? String(value)
    }

    nonisolated private static func formatter(locale: Locale) -> NumberFormatter {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = locale
        formatter.usesGroupingSeparator = false
        formatter.maximumFractionDigits = 3
        return formatter
    }

    @Binding var value: Double
    var bounds = GapInput.tileGapBounds
    var accessibilityLabel = "Gap between tiles in points"
    var onCommit: (Double) -> Void

    func makeNSView(context: Context) -> GapTextField {
        GapTextField(value: value, bounds: bounds, accessibilityLabel: accessibilityLabel, onCommit: commit)
    }

    func updateNSView(_ field: GapTextField, context: Context) {
        field.onCommit = commit
        field.update(value: value)
    }

    private func commit(_ value: Double) {
        self.value = value
        onCommit(value)
    }
}
