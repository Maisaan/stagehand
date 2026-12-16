struct ParkingStatistics {
    var requests = 0
    var skipped = 0
    var readReasons: [String: Int] = [:]

    mutating func take() -> [String: String] {
        defer { self = ParkingStatistics() }
        return ["parkRequests": String(requests), "parkSkipped": String(skipped),
                "parkReadReasons": readReasons.sorted { $0.key < $1.key }
                    .map { "\($0.key):\($0.value)" }.joined(separator: " ")]
    }
}
