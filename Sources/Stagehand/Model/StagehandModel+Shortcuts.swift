import AppKit
import StagehandCore
import StagehandPlatform

extension StagehandModel {
    func setShortcutEnabled(id: String, enabled: Bool) -> String? {
        guard let index = shortcutBindings.firstIndex(where: { $0.id == id }),
              shortcutBindings[index].isEnabled != enabled else { return nil }
        if enabled, let message = conflictMessage(
            key: shortcutBindings[index].key, modifiers: shortcutBindings[index].modifiers, excluding: id
        ) {
            return message
        }
        shortcutBindings[index].isEnabled = enabled
        saveShortcutBindings()
        return nil
    }

    func setShortcut(id: String, key: UInt32, modifiers: UInt32, keyLabel: String) -> String? {
        guard let index = shortcutBindings.firstIndex(where: { $0.id == id }) else { return nil }
        if let issue = ShortcutBinding.validationIssue(key: key, modifiers: modifiers, keyLabel: keyLabel) {
            return issue
        }
        if shortcutBindings[index].isEnabled,
           let message = conflictMessage(key: key, modifiers: modifiers, excluding: id) {
            return message
        }
        shortcutBindings[index].key = key
        shortcutBindings[index].modifiers = modifiers
        shortcutBindings[index].keyLabel = keyLabel
        saveShortcutBindings()
        return nil
    }

    func resetShortcut(id: String) {
        guard let defaultBinding = ShortcutBinding.defaultBinding(id: id),
              let index = shortcutBindings.firstIndex(where: { $0.id == id }) else { return }
        for conflictIndex in shortcutBindings.indices where
            shortcutBindings[conflictIndex].id != id &&
            shortcutBindings[conflictIndex].isEnabled &&
            shortcutBindings[conflictIndex].key == defaultBinding.key &&
            shortcutBindings[conflictIndex].modifiers == defaultBinding.modifiers {
            shortcutBindings[conflictIndex].isEnabled = false
        }
        shortcutBindings[index] = defaultBinding
        saveShortcutBindings()
    }

    func setShortcutRecording(_ recording: Bool) {
        isRecordingShortcut = recording
        input.setShortcutCaptureActive(recording)
        focusGate.setShortcutBindings(recording ? [] : shortcutBindings)
    }

    private func conflictMessage(key: UInt32, modifiers: UInt32, excluding id: String) -> String? {
        ShortcutBinding.conflict(in: shortcutBindings, key: key, modifiers: modifiers, excluding: id)
            .map { "That shortcut is already assigned to \($0.title)." }
    }

    func saveShortcutBindings() {
        ShortcutBinding.save(shortcutBindings, to: preferences)
        input.setShortcutBindings(shortcutBindings)
        updateShortcutHints()
        focusGate.setShortcutBindings(isRecordingShortcut ? [] : shortcutBindings)
    }

    func updateShortcutHints() {
        overlays.setShortcutHints(shortcutBindings, swipeTip: ShortcutHintsModel.swipeTip(
            enabled: shortcutSwipesEnabled, reversed: reverseShortcutSwipeDirection))
    }
}
