struct StageReport {
    var lines: [String] = []
    var failures = 0
    private var outcomes: [String] = []

    var summary: String { outcomes.joined(separator: ", ") }

    mutating func record(_ check: String, failures found: [String], detail: String) {
        record(check, failures: found, okDetail: detail, failureDetail: detail)
    }

    mutating func record(_ check: String, failures found: [String], ok detail: String) {
        record(check, failures: found, okDetail: detail, failureDetail: nil)
    }

    mutating func notRun(_ check: String, _ reason: String) {
        lines.append("\(check): not run (\(reason))")
        outcomes.append("\(check.lowercased()) not run")
    }

    private mutating func record(_ check: String, failures found: [String], okDetail: String, failureDetail: String?) {
        if found.isEmpty {
            lines.append("\(check): ok (\(okDetail))")
            outcomes.append("\(check.lowercased()) ok")
        } else {
            lines += found.map { "FAIL: \(check.lowercased()): \($0)" }
            if let failureDetail { lines.append("  \(check) measured: \(failureDetail)") }
            failures += found.count
            outcomes.append("\(check.lowercased()) FAIL")
        }
    }
}
