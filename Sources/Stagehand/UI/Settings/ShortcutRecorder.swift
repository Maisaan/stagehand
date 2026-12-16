import AppKit
import Carbon
import SwiftUI
import StagehandPlatform

struct ShortcutRecorder: NSViewRepresentable {
    let title: String
    let label: String
    let onRecord: (UInt32, UInt32, String) -> Void
    let onRecordingChange: (Bool) -> Void

    func makeNSView(context: Context) -> ShortcutRecorderButton {
        let button = ShortcutRecorderButton()
        button.update(actionTitle: title, label: label, onRecord: onRecord, onRecordingChange: onRecordingChange)
        return button
    }

    func updateNSView(_ button: ShortcutRecorderButton, context: Context) {
        button.update(actionTitle: title, label: label, onRecord: onRecord, onRecordingChange: onRecordingChange)
    }

    static func dismantleNSView(_ button: ShortcutRecorderButton, coordinator: ()) {
        button.stopRecording()
    }
}

final class ShortcutRecorderButton: NSButton {
    private static weak var activeRecorder: ShortcutRecorderButton?

    private var bindingLabel = ""
    private var monitor: Any?
    private var cancellationObservers: [NSObjectProtocol] = []
    private var onRecord: ((UInt32, UInt32, String) -> Void)?
    private var onRecordingChange: ((Bool) -> Void)?
    private(set) var isRecording = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        bezelStyle = .rounded
        controlSize = .small
        font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        target = self
        action = #selector(toggleRecording)
        setButtonType(.momentaryPushIn)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(
        actionTitle: String,
        label: String,
        onRecord: @escaping (UInt32, UInt32, String) -> Void,
        onRecordingChange: @escaping (Bool) -> Void
    ) {
        setAccessibilityLabel("Record shortcut for \(actionTitle)")
        bindingLabel = label
        self.onRecord = onRecord
        self.onRecordingChange = onRecordingChange
        if !isRecording { updatePrompt() }
    }

    private func updatePrompt() {
        title = isRecording ? "Press shortcut" : bindingLabel
        setAccessibilityValue(title)
        setAccessibilityHelp(isRecording ? "Press Escape to cancel." : nil)
    }

    @objc private func toggleRecording() {
        if isRecording {
            stopRecording()
            return
        }
        Self.activeRecorder?.stopRecording()
        Self.activeRecorder = self
        isRecording = true
        updatePrompt()
        onRecordingChange?(true)
        window?.makeFirstResponder(self)
        if let window {
            cancellationObservers.append(NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.stopRecording() }
            })
        }
        cancellationObservers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: NSApp,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopRecording() }
        })
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isRecording else { return event }
            self.record(event)
            return nil
        }
    }

    func stopRecording() {
        guard isRecording else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        for observer in cancellationObservers { NotificationCenter.default.removeObserver(observer) }
        cancellationObservers.removeAll()
        monitor = nil
        isRecording = false
        if Self.activeRecorder === self { Self.activeRecorder = nil }
        updatePrompt()
        onRecordingChange?(false)
    }

    private func record(_ event: NSEvent) {
        // NSEvent's device-independent modifier bits match CGEventFlags.
        let modifiers = ShortcutBinding.carbonModifiers(
            for: CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))
        )
        // Caps Lock is a recordable modifier, but it must not turn Esc into a shortcut.
        if event.keyCode == UInt16(kVK_Escape), modifiers & ~UInt32(alphaLock) == 0 {
            stopRecording()
            return
        }
        onRecord?(UInt32(event.keyCode), modifiers, Self.keyLabel(for: event))
        stopRecording()
    }

    private static func keyLabel(for event: NSEvent) -> String {
        let functionKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8,
                            kVK_F9, kVK_F10, kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15,
                            kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]
        if let index = functionKeys.firstIndex(of: Int(event.keyCode)) { return "F\(index + 1)" }
        switch Int(event.keyCode) {
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_Escape: return "esc"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Space: return "space"
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_Home: return "home"
        case kVK_End: return "end"
        case kVK_PageUp: return "page up"
        case kVK_PageDown: return "page down"
        case kVK_ANSI_Equal where event.modifierFlags.contains(.shift): return "+"
        default:
            let characters = event.charactersIgnoringModifiers?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let characters, !characters.isEmpty { return characters.uppercased() }
            return "key \(event.keyCode)"
        }
    }
}
