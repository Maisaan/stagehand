extension Array where Element: Comparable {
    func atPercentile(_ fraction: Double) -> Element {
        self[Swift.min(count - 1, Int(Double(count) * fraction))]
    }
}
