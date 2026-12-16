import Foundation

struct DiagnosticLogEntry {
    let timestamp: String
    let event: String
    let details: [String: String]
}

extension DiagnosticLogger {
    func entries(since start: String) -> [DiagnosticLogEntry]? {
        flush()
        let texts = [rotatedLogURL, logURL].compactMap { try? String(contentsOf: $0, encoding: .utf8) }
        guard !texts.isEmpty else { return nil }
        return texts.flatMap { Self.entries(in: $0, since: start) }
    }

    static func entries(in text: String, since start: String) -> [DiagnosticLogEntry] {
        text.split(separator: "\n").compactMap { line in
            guard let entry = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let timestamp = entry["timestamp"] as? String, timestamp >= start,
                  let event = entry["event"] as? String else { return nil }
            return DiagnosticLogEntry(timestamp: timestamp, event: event,
                                      details: entry["details"] as? [String: String] ?? [:])
        }
    }
}
