import AppKit
import Carbon
import os
import StagehandCore
import Testing
@testable import StagehandPlatform
import StagehandTestSupport

@Test func shortcutSwipeStartsOnlyForAnEnabledArrowChord() {
    let baseFlags: CGEventFlags = [.maskControl, .maskAlternate]
    let commandFlags = baseFlags.union(.maskCommand)
    let bindings = ShortcutBinding.defaults
    #expect(shortcutGestureModifiers(for: baseFlags, bindings: bindings) == UInt32(controlKey | optionKey))
    #expect(shortcutGestureModifiers(for: commandFlags, bindings: bindings) == UInt32(controlKey | optionKey | cmdKey))
    #expect(shortcutGestureModifiers(for: [], bindings: bindings) == nil)
    #expect(shortcutGestureModifiers(for: [.maskControl], bindings: bindings) == nil)
    // ⌃⌥⇧ and ⌃⌥⌘⇧ are bound with the arrows too, so those combinations swipe.
    #expect(shortcutGestureModifiers(for: baseFlags.union(.maskShift), bindings: bindings)
        == UInt32(controlKey | optionKey | shiftKey))
    #expect(shortcutGestureModifiers(for: commandFlags.union(.maskShift), bindings: bindings)
        == UInt32(controlKey | optionKey | cmdKey | shiftKey))
    #expect(shortcutGestureModifiers(for: [.maskControl, .maskShift], bindings: bindings) == nil)
}

@Test func tileChordsResolveAndSwipeThroughTheirArrows() throws {
    let base = UInt32(controlKey | optionKey)
    let command = base | UInt32(cmdKey)
    let shifted = base | UInt32(shiftKey)
    let commandShifted = shifted | UInt32(cmdKey)
    let chords: [(Int, UInt32, NavigationAction)] = [
        (kVK_UpArrow, base, .focusPaneAbove), (kVK_DownArrow, base, .focusPaneBelow),
        (kVK_LeftArrow, command, .moveWindowLeftInTile), (kVK_RightArrow, command, .moveWindowRightInTile),
        (kVK_UpArrow, command, .moveWindowUpInTile), (kVK_DownArrow, command, .moveWindowDownInTile),
        (kVK_UpArrow, shifted, .shareWindowUpSpace), (kVK_DownArrow, shifted, .shareWindowDownSpace),
        (kVK_LeftArrow, commandShifted, .reorderPrevious), (kVK_RightArrow, commandShifted, .reorderNext),
        (kVK_ANSI_U, base, .arrangeTile(.single)), (kVK_ANSI_S, base, .arrangeTile(.sideBySide)),
        (kVK_ANSI_T, base, .arrangeTile(.stacked)), (kVK_ANSI_G, base, .arrangeTile(.grid)),
        (kVK_ANSI_W, base, .arrangeTile(.wideOverTwo)),
    ]
    for (key, modifiers, action) in chords {
        #expect(ShortcutBinding.action(forKey: UInt32(key), modifiers: modifiers,
                                       in: ShortcutBinding.defaults) == action)
    }
    for (key, modifiers) in [(kVK_LeftArrow, shifted), (kVK_RightArrow, shifted),
                             (kVK_UpArrow, commandShifted), (kVK_DownArrow, commandShifted)] {
        #expect(ShortcutBinding.action(forKey: UInt32(key), modifiers: modifiers,
                                       in: ShortcutBinding.defaults) == nil)
    }
    // Arrow shortcut swipes look the arrow up under the held modifiers, so every
    // arrow chord's swipe reaches the same action with no change to the recognizer.
    let bindings = ShortcutBinding.defaults
    for reversed in [true, false] {
        let sign = reversed ? -1.0 : 1.0
        func swipe(_ axis: GestureAxis, _ displacement: Double, _ modifiers: UInt32) -> NavigationAction? {
            gestureShortcutAction(axis: axis, displacement: displacement * sign, modifiers: modifiers,
                                  bindings: bindings, reverseDirection: reversed)
        }
        #expect(swipe(.vertical, -0.1, base) == .focusPaneBelow)
        #expect(swipe(.vertical, 0.1, base) == .focusPaneAbove)
        #expect(swipe(.horizontal, 0.1, command) == .moveWindowRightInTile)
        #expect(swipe(.horizontal, -0.1, command) == .moveWindowLeftInTile)
        #expect(swipe(.vertical, -0.1, command) == .moveWindowDownInTile)
        #expect(swipe(.vertical, 0.1, command) == .moveWindowUpInTile)
        #expect(swipe(.vertical, -0.1, shifted) == .shareWindowDownSpace)
        #expect(swipe(.vertical, 0.1, shifted) == .shareWindowUpSpace)
        #expect(swipe(.horizontal, 0.1, shifted) == nil)
        #expect(swipe(.horizontal, 0.1, commandShifted) == .reorderNext)
        #expect(swipe(.horizontal, -0.1, commandShifted) == .reorderPrevious)
        #expect(swipe(.vertical, 0.1, commandShifted) == nil)
    }
}

@Test func defaultShortcutsNeverShareAChordAndNewBindingsComeLast() {
    let defaults = ShortcutBinding.defaults
    let enabled = defaults.filter(\.isEnabled)
    #expect(Set(enabled.map(\.chordIgnoringCapsLock)).count == enabled.count)
    #expect(defaults.filter { !$0.isEnabled }.map(\.id)
        == ["previousWidthPreset", "moveSpaceToPreviousDisplay", "moveSpaceToNextDisplay"])
    #expect(Set(defaults.map(\.id)).count == defaults.count)
    // Load turns off the later of two equal chords, so bindings added later must
    // come last for a user's recorded chord to win over a new default. The four
    // stack bindings were replaced in place.
    #expect(defaults.suffix(16).map(\.id) == [
        "moveWindowLeftInTile", "moveWindowRightInTile", "focusPaneAbove", "focusPaneBelow",
        "moveWindowUpInTile", "moveWindowDownInTile",
        "layoutSingle", "layoutSideBySide", "layoutStacked", "layoutGrid", "layoutWideOverTwo",
        "moveSpaceToPreviousDisplay", "moveSpaceToNextDisplay", "shareWindowUpSpace", "shareWindowDownSpace",
        "toggleFileExplorer",
    ])
    #expect(defaults.filter { $0.group == .displayMoving }.map(\.action)
        == [.moveSpaceToDisplay(direction: -1), .moveSpaceToDisplay(direction: 1)])
    #expect(defaults.filter { $0.group == .tileLayout }.count == 5)
}

@Test func aNewDefaultThatCollidesWithARecordedChordIsTurnedOffAndReportedOnce() throws {
    let preferences = TemporaryDefaults()
    defer { preferences.remove() }
    let defaults = preferences.defaults
    // Saved before tiles, with Previous window recorded on ⌃⌥⌘← and the old stack
    // bindings, whose ids no longer exist.
    let tileGroupIDs: Set = ["moveWindowLeftInTile", "moveWindowRightInTile", "focusPaneAbove", "focusPaneBelow",
                             "moveWindowUpInTile", "moveWindowDownInTile", "layoutSingle", "layoutSideBySide",
                             "layoutStacked", "layoutGrid", "layoutWideOverTwo"]
    var bindings = ShortcutBinding.defaults.filter { !tileGroupIDs.contains($0.id) }
    let previous = try #require(bindings.firstIndex { $0.id == "focusPrevious" })
    bindings[previous].modifiers = UInt32(controlKey | optionKey | cmdKey)
    var saved = bindings.map {
        ["id": $0.id, "key": $0.key, "modifiers": $0.modifiers,
         "keyLabel": $0.keyLabel, "isEnabled": $0.isEnabled] as [String: Any]
    }
    for (id, key) in [("stackPrevious", kVK_LeftArrow), ("stackNext", kVK_RightArrow),
                      ("focusMemberAbove", kVK_UpArrow), ("focusMemberBelow", kVK_DownArrow)] {
        saved.append(["id": id, "key": key, "modifiers": controlKey | optionKey | shiftKey,
                      "keyLabel": "x", "isEnabled": true])
    }
    defaults.set(try JSONSerialization.data(withJSONObject: saved), forKey: ShortcutBinding.preferenceKey)
    defaults.set(1, forKey: "shortcutBindingsVersion")

    let first = ShortcutBinding.loadReportingIssues(from: defaults)
    #expect(first.bindings.map(\.id) == ShortcutBinding.defaults.map(\.id))
    #expect(first.bindings.first { $0.id == "focusPrevious" }?.isEnabled == true)
    #expect(first.bindings.first { $0.id == "focusPrevious" }?.modifiers == UInt32(controlKey | optionKey | cmdKey))
    #expect(first.bindings.first { $0.id == "moveWindowLeftInTile" }?.isEnabled == false)
    #expect(first.bindings.first { $0.id == "moveWindowRightInTile" }?.isEnabled == true)
    #expect(first.issues.count == 1)
    #expect(first.issues.first?.contains("Previous window") == true)

    let second = ShortcutBinding.loadReportingIssues(from: defaults)
    #expect(second.issues.isEmpty)
    #expect(second.bindings == first.bindings)
}

@Test func shortcutSwipesUseTheOppositeArrowForEveryDirection() throws {
    let modifiers = UInt32(cmdKey | controlKey | optionKey)
    #expect(gestureShortcutAction(
        axis: .horizontal,
        displacement: -0.1,
        modifiers: modifiers,
        bindings: ShortcutBinding.defaults
    ) == .moveWindowRightInTile)
    #expect(gestureShortcutAction(
        axis: .horizontal,
        displacement: 0.1,
        modifiers: modifiers,
        bindings: ShortcutBinding.defaults
    ) == .moveWindowLeftInTile)
    #expect(gestureShortcutAction(
        axis: .vertical,
        displacement: 0.1,
        modifiers: modifiers,
        bindings: ShortcutBinding.defaults
    ) == .moveWindowDownInTile)
    #expect(gestureShortcutAction(
        axis: .vertical,
        displacement: -0.1,
        modifiers: modifiers,
        bindings: ShortcutBinding.defaults
    ) == .moveWindowUpInTile)
    let base = UInt32(controlKey | optionKey)
    #expect(gestureShortcutAction(
        axis: .horizontal, displacement: -0.1, modifiers: base, bindings: ShortcutBinding.defaults
    ) == .focusNext)
    #expect(gestureShortcutAction(
        axis: .horizontal, displacement: 0.1, modifiers: base, bindings: ShortcutBinding.defaults
    ) == .focusPrevious)
    #expect(gestureShortcutAction(
        axis: .vertical, displacement: 0.1, modifiers: base, bindings: ShortcutBinding.defaults
    ) == .focusPaneBelow)
    #expect(gestureShortcutAction(
        axis: .vertical, displacement: -0.1, modifiers: base, bindings: ShortcutBinding.defaults
    ) == .focusPaneAbove)
    var bindings = ShortcutBinding.defaults
    let nextIndex = try #require(bindings.firstIndex { $0.id == "moveWindowRightInTile" })
    bindings[nextIndex].isEnabled = false
    #expect(gestureShortcutAction(
        axis: .horizontal, displacement: -0.1, modifiers: modifiers, bindings: bindings
    ) == nil)
    let settingsIndex = try #require(bindings.firstIndex { $0.id == "showSettings" })
    let unusedModifiers = UInt32(controlKey | cmdKey)
    bindings[settingsIndex].key = UInt32(kVK_DownArrow)
    bindings[settingsIndex].modifiers = unusedModifiers
    #expect(gestureShortcutAction(
        axis: .vertical, displacement: 0.1, modifiers: unusedModifiers, bindings: bindings
    ) == .showSettings)
}

@Test func directionToggleRestoresMatchingArrowSwipesWithoutChangingKeyboardBindings() throws {
    let modifiers = UInt32(cmdKey | controlKey | optionKey)
    var bindings = ShortcutBinding.defaults
    #expect(gestureShortcutAction(axis: .horizontal, displacement: -0.1,
                                  modifiers: modifiers, bindings: bindings,
                                  reverseDirection: false) == .moveWindowLeftInTile)
    #expect(gestureShortcutAction(axis: .horizontal, displacement: 0.1,
                                  modifiers: modifiers, bindings: bindings,
                                  reverseDirection: false) == .moveWindowRightInTile)
    #expect(gestureShortcutAction(axis: .vertical, displacement: 0.1,
                                  modifiers: modifiers, bindings: bindings,
                                  reverseDirection: false) == .moveWindowUpInTile)
    #expect(gestureShortcutAction(axis: .vertical, displacement: -0.1,
                                  modifiers: modifiers, bindings: bindings,
                                  reverseDirection: false) == .moveWindowDownInTile)
    #expect(ShortcutBinding.action(forKey: UInt32(kVK_LeftArrow), modifiers: modifiers,
                                   in: bindings) == .moveWindowLeftInTile)
    let settingsIndex = try #require(bindings.firstIndex { $0.id == "showSettings" })
    let unusedModifiers = UInt32(controlKey | cmdKey)
    bindings[settingsIndex].key = UInt32(kVK_UpArrow)
    bindings[settingsIndex].modifiers = unusedModifiers
    #expect(gestureShortcutAction(axis: .vertical, displacement: 0.1,
                                  modifiers: unusedModifiers, bindings: bindings,
                                  reverseDirection: false) == .showSettings)
}

@Test func adjacentShareBindingsWorkForKeysAndCanBeDisabledForSwipes() throws {
    let modifiers = UInt32(controlKey | optionKey | shiftKey)
    var bindings = ShortcutBinding.defaults
    #expect(ShortcutBinding.action(forKey: UInt32(kVK_UpArrow), modifiers: modifiers,
                                   in: bindings) == .shareWindowUpSpace)
    #expect(ShortcutBinding.action(forKey: UInt32(kVK_DownArrow), modifiers: modifiers,
                                   in: bindings) == .shareWindowDownSpace)
    let downIndex = try #require(bindings.firstIndex { $0.id == "shareWindowDownSpace" })
    bindings[downIndex].isEnabled = false
    #expect(ShortcutBinding.action(forKey: UInt32(kVK_DownArrow), modifiers: modifiers,
                                   in: bindings) == nil)
    #expect(gestureShortcutAction(axis: .vertical, displacement: 0.1,
                                  modifiers: modifiers, bindings: bindings) == nil)
}

@Test func plainVerticalSwipesStepThroughPanesLikeTheArrows() {
    func action(dy direction: Double) -> NavigationAction? {
        var recognizer = NavigationGestureRecognizer(fingerCount: 3)
        _ = recognizer.update(contacts: contacts(), timestamp: 0)
        for frame in 1 ... 20 {
            _ = recognizer.update(contacts: contacts(dy: direction * Double(frame) / 100), timestamp: Double(frame) / 60)
        }
        guard case .ended(_, _, let action, _) = recognizer.update(contacts: [], timestamp: 0.5) else { return nil }
        return action
    }
    let up = action(dy: 1)
    let down = action(dy: -1)
    #expect([up, down] == [.focusPaneAbove, .focusPaneBelow] || [up, down] == [.focusPaneBelow, .focusPaneAbove])
}

@Test func shortcutSwipeCompletionKeepsReorderActionBeforeKeyboardDelivery() {
    var pending = GestureEventBuffer()
    pending.append(.began(axis: .horizontal, displacement: -0.02, mode: .shortcut))
    pending.append(.ended(displacement: -0.1, velocity: -1, action: .reorderPrevious, mode: .shortcut))
    let completion = pending.takeCompletion()
    #expect(completion?.recognizerAction == .reorderPrevious)
    #expect(completion?.mode == .shortcut)
    #expect(pending.drain().map(\.event).isEmpty)
}

@Test(arguments: [
    (kVK_ANSI_Minus, CGEventFlags([.maskControl, .maskAlternate]), NavigationAction.shrinkWidth),
    (kVK_ANSI_Equal, CGEventFlags([.maskControl, .maskAlternate]), .growWidth),
    (kVK_ANSI_Minus, CGEventFlags([.maskControl, .maskAlternate, .maskCommand]), .shrinkHeight),
    (kVK_ANSI_Equal, CGEventFlags([.maskControl, .maskAlternate, .maskCommand]), .growHeight),
    (kVK_ANSI_0, CGEventFlags([.maskControl, .maskAlternate]), .nextWidthPreset),
])
func sizeShortcutChordsResolve(key: Int, flags: CGEventFlags, action: NavigationAction) throws {
    let event = try #require(CGEvent(
        keyboardEventSource: nil,
        virtualKey: CGKeyCode(key),
        keyDown: true
    ))
    event.flags = flags
    #expect(ShortcutBinding.action(for: event) == action)
}

@Test func persistedShortcutsRejectUnsafeAndDuplicateChords() throws {
    let preferences = TemporaryDefaults()
    defer { preferences.remove() }
    let defaults = preferences.defaults
    var bindings = ShortcutBinding.defaults
    let focusNext = try #require(bindings.firstIndex { $0.id == "focusNext" })
    bindings[focusNext].key = UInt32(kVK_ANSI_K)
    bindings[focusNext].modifiers = 0
    bindings[focusNext].keyLabel = "K"
    let settings = try #require(bindings.firstIndex { $0.id == "showSettings" })
    let previous = try #require(bindings.first { $0.id == "focusPrevious" })
    bindings[settings].key = previous.key
    bindings[settings].modifiers = previous.modifiers
    bindings[settings].keyLabel = previous.keyLabel
    let saved = bindings.map {
        ["id": $0.id, "key": $0.key, "modifiers": $0.modifiers,
         "keyLabel": $0.keyLabel, "isEnabled": $0.isEnabled] as [String: Any]
    }
    defaults.set(try JSONSerialization.data(withJSONObject: saved), forKey: ShortcutBinding.preferenceKey)
    defaults.set(1, forKey: "shortcutBindingsVersion")

    let result = ShortcutBinding.loadReportingIssues(from: defaults)
    let loaded = result.bindings
    // An unsafe saved chord reverts to the default chord but stays off until the user re-enables it.
    var expectedNext = try #require(ShortcutBinding.defaultBinding(id: "focusNext"))
    expectedNext.isEnabled = false
    #expect(loaded.first { $0.id == "focusNext" } == expectedNext)
    #expect(loaded.first { $0.id == "focusPrevious" }?.isEnabled == true)
    #expect(loaded.first { $0.id == "showSettings" }?.isEnabled == false)
    #expect(result.issues.count == 2)
    #expect(result.issues[0].hasPrefix("Next window was turned off"))
    #expect(result.issues[1].hasPrefix("Open settings was turned off"))
    #expect(ShortcutBinding.loadReportingIssues(from: defaults).bindings == loaded)
}

@Test(arguments: [
    (kVK_ANSI_K, UInt32(shiftKey), false),
    (kVK_ANSI_K, UInt32(alphaLock), false),
    (kVK_ANSI_K, UInt32(shiftKey | alphaLock), false),
    (kVK_ANSI_K, 0, false),
    (kVK_ANSI_K, UInt32(controlKey), true),
    (kVK_ANSI_K, UInt32(optionKey | shiftKey), true),
    (kVK_ANSI_K, UInt32(cmdKey | alphaLock), true),
    (kVK_ANSI_Q, UInt32(cmdKey), false),
    (kVK_ANSI_Q, UInt32(cmdKey | alphaLock), false),
    (kVK_ANSI_Q, UInt32(cmdKey | shiftKey), true),
    (kVK_ANSI_W, UInt32(cmdKey), false),
    (kVK_Tab, UInt32(cmdKey), false),
    (kVK_Space, UInt32(cmdKey), false),
    (kVK_ANSI_H, UInt32(cmdKey), false),
    (kVK_ANSI_M, UInt32(cmdKey), false),
    (kVK_ANSI_Q, UInt32(controlKey | cmdKey), false),
    (kVK_Escape, UInt32(optionKey | cmdKey), false),
    (0x80, UInt32(controlKey), false),
    (kVK_ANSI_K, UInt32(controlKey | 1 << 20), false),
])
func shortcutValidationRequiresARealModifierAndSparesSystemChords(key: Int, modifiers: UInt32, valid: Bool) {
    let issue = ShortcutBinding.validationIssue(key: UInt32(key), modifiers: modifiers, keyLabel: "K")
    #expect((issue == nil) == valid, "\(String(describing: issue))")
}

@Test func everyDefaultShortcutPassesValidation() {
    for binding in ShortcutBinding.defaults {
        #expect(ShortcutBinding.validationIssue(key: binding.key, modifiers: binding.modifiers,
                                                keyLabel: binding.keyLabel) == nil, Comment(rawValue: binding.id))
    }
}

@Test func chordsThatDifferOnlyByCapsLockConflict() throws {
    var bindings = ShortcutBinding.defaults
    let index = try #require(bindings.firstIndex { $0.id == "focusNext" })
    bindings[index].key = UInt32(kVK_ANSI_K)
    bindings[index].modifiers = UInt32(controlKey)
    bindings[index].keyLabel = "K"
    #expect(ShortcutBinding.conflict(in: bindings, key: UInt32(kVK_ANSI_K), modifiers: UInt32(controlKey | alphaLock),
                                     excluding: "focusPrevious")?.id == "focusNext")
    #expect(ShortcutBinding.conflict(in: bindings, key: UInt32(kVK_ANSI_K), modifiers: UInt32(controlKey),
                                     excluding: "focusNext") == nil)
    #expect(ShortcutBinding.conflict(in: bindings, key: UInt32(kVK_ANSI_K), modifiers: UInt32(controlKey | shiftKey),
                                     excluding: "focusPrevious") == nil)
}

@Test func loadTurnsOffOutOfRangeKeysAndCapsLockDuplicates() throws {
    let preferences = TemporaryDefaults()
    defer { preferences.remove() }
    let defaults = preferences.defaults
    var bindings = ShortcutBinding.defaults
    let grow = try #require(bindings.firstIndex { $0.id == "growWidth" })
    bindings[grow].key = 0x1FF
    bindings[grow].keyLabel = "?"
    let settings = try #require(bindings.firstIndex { $0.id == "showSettings" })
    let previous = try #require(bindings.first { $0.id == "focusPrevious" })
    bindings[settings].key = previous.key
    bindings[settings].modifiers = previous.modifiers | UInt32(alphaLock)
    bindings[settings].keyLabel = previous.keyLabel
    let saved = bindings.map {
        ["id": $0.id, "key": $0.key, "modifiers": $0.modifiers,
         "keyLabel": $0.keyLabel, "isEnabled": $0.isEnabled] as [String: Any]
    }
    defaults.set(try JSONSerialization.data(withJSONObject: saved), forKey: ShortcutBinding.preferenceKey)
    defaults.set(1, forKey: "shortcutBindingsVersion")

    let result = ShortcutBinding.loadReportingIssues(from: defaults)
    #expect(result.bindings.first { $0.id == "growWidth" }?.isEnabled == false)
    #expect(result.bindings.first { $0.id == "growWidth" }?.key == ShortcutBinding.defaultBinding(id: "growWidth")?.key)
    #expect(result.bindings.first { $0.id == "showSettings" }?.isEnabled == false)
    #expect(result.bindings.first { $0.id == "focusPrevious" }?.isEnabled == true)
    #expect(result.issues.count == 2)
    #expect(result.issues.contains { $0.contains("Open settings") && $0.contains("Previous window") })
}

@Test func legacyWidthDefaultsMigrateWithoutOverwritingCustomBindings() throws {
    let preferences = TemporaryDefaults()
    defer { preferences.remove() }
    let defaults = preferences.defaults
    var bindings = ShortcutBinding.defaults
    let shrink = try #require(bindings.firstIndex { $0.id == "shrinkWidth" })
    bindings[shrink].key = UInt32(kVK_ANSI_1)
    bindings[shrink].modifiers = UInt32(optionKey | cmdKey)
    bindings[shrink].keyLabel = "1"
    let grow = try #require(bindings.firstIndex { $0.id == "growWidth" })
    bindings[grow].key = UInt32(kVK_ANSI_K)
    bindings[grow].modifiers = UInt32(controlKey)
    bindings[grow].keyLabel = "K"
    let saved = bindings.map {
        ["id": $0.id, "key": $0.key, "modifiers": $0.modifiers,
         "keyLabel": $0.keyLabel, "isEnabled": $0.isEnabled] as [String: Any]
    }
    defaults.set(try JSONSerialization.data(withJSONObject: saved), forKey: ShortcutBinding.preferenceKey)

    let loaded = ShortcutBinding.loadReportingIssues(from: defaults).bindings
    #expect(loaded.first { $0.id == "shrinkWidth" } == ShortcutBinding.defaultBinding(id: "shrinkWidth"))
    #expect(loaded.first { $0.id == "growWidth" }?.key == UInt32(kVK_ANSI_K))
    #expect(loaded.first { $0.id == "growWidth" }?.modifiers == UInt32(controlKey))
}

@Test func capsLockIsOptionalUnlessTheBindingRequiresIt() throws {
    var bindings = ShortcutBinding.defaults
    let index = try #require(bindings.firstIndex { $0.id == "focusNext" })
    bindings[index].key = UInt32(kVK_ANSI_K)
    bindings[index].modifiers = UInt32(alphaLock)
    bindings[index].keyLabel = "K"
    let event = try #require(CGEvent(
        keyboardEventSource: nil,
        virtualKey: CGKeyCode(kVK_ANSI_K),
        keyDown: true
    ))
    event.flags = [.maskAlphaShift]
    #expect(ShortcutBinding.action(for: event, in: bindings) == .focusNext)
    event.flags = []
    #expect(ShortcutBinding.action(for: event, in: bindings) == nil)

    let defaultEvent = try #require(CGEvent(
        keyboardEventSource: nil,
        virtualKey: CGKeyCode(kVK_RightArrow),
        keyDown: true
    ))
    defaultEvent.flags = [.maskControl, .maskAlternate, .maskAlphaShift]
    #expect(ShortcutBinding.action(for: defaultEvent) == .focusNext)
}
