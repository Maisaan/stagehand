import Carbon
import Foundation

extension ShortcutBinding {
    public static let preferenceKey = "shortcutBindings"
    private static let preferenceVersionKey = "shortcutBindingsVersion"
    private static let preferenceVersion = 1

    private struct SavedBinding: Codable {
        let id: String
        let key: UInt32
        let modifiers: UInt32
        let keyLabel: String
        let isEnabled: Bool
    }

    public struct LoadResult: Sendable {
        public let bindings: [ShortcutBinding]
        /// Saved bindings that were turned off or replaced, in user-facing words.
        public let issues: [String]
    }

    /// Saved chords that fail validation revert to their default chord and are turned off,
    /// so a stale or hand-edited preference can never capture ordinary typing or a system chord.
    public static func loadReportingIssues(from userDefaults: UserDefaults = .standard) -> LoadResult {
        guard let data = userDefaults.data(forKey: preferenceKey) else {
            return LoadResult(bindings: defaults, issues: [])
        }
        guard let saved = try? JSONDecoder().decode([SavedBinding].self, from: data) else {
            return LoadResult(bindings: defaults, issues: ["Saved shortcuts couldn't be read, so the defaults are in use."])
        }
        var issues: [String] = []
        let savedByID = Dictionary(saved.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let shouldMigrateLegacyWidthBindings = userDefaults.integer(forKey: preferenceVersionKey) < preferenceVersion
        var migrated = false
        var bindings = defaults.map { defaultBinding in
            guard let value = savedByID[defaultBinding.id] else { return defaultBinding }
            var binding = defaultBinding
            if let issue = validationIssue(key: value.key, modifiers: value.modifiers, keyLabel: value.keyLabel) {
                binding.isEnabled = false
                issues.append("\(defaultBinding.title) was turned off because its saved shortcut isn't allowed. \(issue)")
                return binding
            }
            if shouldMigrateLegacyWidthBindings,
               Self.isLegacyWidthDefault(id: value.id, key: value.key, modifiers: value.modifiers) {
                migrated = true
            } else {
                binding.key = value.key
                binding.modifiers = value.modifiers
                binding.keyLabel = value.keyLabel
            }
            binding.isEnabled = value.isEnabled
            return binding
        }
        var usedChords: [UInt64: String] = [:]
        var newDefaultTurnedOff = false
        for index in bindings.indices where bindings[index].isEnabled {
            let chord = bindings[index].chordIgnoringCapsLock
            if let owner = usedChords[chord] {
                bindings[index].isEnabled = false
                issues.append("\(bindings[index].title) was turned off because \(bindings[index].label) is also assigned to \(owner).")
                // A binding added after these were saved has no saved state, so it
                // would collide and be reported again at every launch. Saving it as
                // off reports it once; the user can record another chord for it.
                if savedByID[bindings[index].id] == nil { newDefaultTurnedOff = true }
            } else {
                usedChords[chord] = bindings[index].title
            }
        }
        if migrated || newDefaultTurnedOff { save(bindings, to: userDefaults) }
        return LoadResult(bindings: bindings, issues: issues)
    }

    public static func save(_ bindings: [Self], to userDefaults: UserDefaults = .standard) {
        let saved = bindings.map {
            SavedBinding(id: $0.id, key: $0.key, modifiers: $0.modifiers,
                         keyLabel: $0.keyLabel, isEnabled: $0.isEnabled)
        }
        guard let data = try? JSONEncoder().encode(saved) else { return }
        userDefaults.set(data, forKey: preferenceKey)
        userDefaults.set(preferenceVersion, forKey: preferenceVersionKey)
    }

    private static func isLegacyWidthDefault(id: String, key: UInt32, modifiers: UInt32) -> Bool {
        switch id {
        case "shrinkWidth":
            key == UInt32(kVK_ANSI_1) && modifiers == UInt32(optionKey | cmdKey)
        case "growWidth":
            key == UInt32(kVK_ANSI_2) && modifiers == UInt32(optionKey | cmdKey)
        default:
            false
        }
    }
}
