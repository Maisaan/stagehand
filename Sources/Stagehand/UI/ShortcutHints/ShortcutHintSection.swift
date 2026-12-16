import Combine
import StagehandPlatform

/// One line in the shortcut ribbon: modifiers, keys, and what they do.
struct ShortcutHint: Equatable, Identifiable {
    let title: String
    let modifiers: String
    let keys: [String]
    var id: String { title + modifiers + keys.joined() }
}

/// A titled group of shortcuts for one kind of task.
struct ShortcutHintSection: Equatable, Identifiable {
    let title: String
    let hints: [ShortcutHint]
    var id: String { title }

    /// The ribbon's sections, built from the current bindings so edited chords show as edited.
    /// Disabled bindings are left out, and a section with nothing enabled disappears.
    static func sections(for bindings: [ShortcutBinding]) -> [Self] {
        let byID = Dictionary(bindings.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func hints(_ title: String, _ ids: [String], collapsingRuns: Bool = false) -> [ShortcutHint] {
            let enabled = ids.compactMap { byID[$0] }.filter(\.isEnabled)
            // A rebound chord may give one entry different modifiers; each gets its own line.
            var groups: [(modifiers: String, bindings: [ShortcutBinding])] = []
            for binding in enabled {
                if let index = groups.firstIndex(where: { $0.modifiers == binding.modifierLabel }) {
                    groups[index].bindings.append(binding)
                } else {
                    groups.append((binding.modifierLabel, [binding]))
                }
            }
            return groups.map { group in
                let keys = collapsingRuns && group.bindings.count > 3
                    ? ["\(group.bindings[0].keyLabel)–\(group.bindings[group.bindings.count - 1].keyLabel)"]
                    : group.bindings.map(\.keyLabel)
                return ShortcutHint(title: title, modifiers: group.modifiers, keys: keys)
            }
        }
        let spaces = (1...9).map(String.init)
        let sections = [
            Self(title: "Navigate", hints:
                hints("Window", ["focusPrevious", "focusNext"])
                + hints("Pane or space", ["focusPaneAbove", "focusPaneBelow"])
                + hints("Go to space", spaces.map { "goToSpace.\($0)" }, collapsingRuns: true)),
            Self(title: "Move window", hints:
                hints("Window", ["moveWindowLeftInTile", "moveWindowRightInTile",
                                 "moveWindowUpInTile", "moveWindowDownInTile"])
                + hints("Whole tile", ["reorderPrevious", "reorderNext"])
                + hints("To space", spaces.map { "moveToSpace.\($0)" }, collapsingRuns: true)
                + hints("Share up or down", ["shareWindowUpSpace", "shareWindowDownSpace"])
                + hints("Share with", spaces.map { "shareToSpace.\($0)" }, collapsingRuns: true)
                + hints("Space to display", ["moveSpaceToPreviousDisplay", "moveSpaceToNextDisplay"])),
            Self(title: "Tile", hints:
                hints("Layouts", ["layoutSingle", "layoutSideBySide", "layoutStacked", "layoutGrid",
                                  "layoutWideOverTwo"])),
            Self(title: "Size", hints:
                hints("Width", ["shrinkWidth", "growWidth"])
                + hints("Height", ["shrinkHeight", "growHeight"])
                + hints("Next preset", ["nextWidthPreset"])
                + hints("Previous preset", ["previousWidthPreset"])),
            Self(title: "Stagehand", hints:
                hints("Pause", ["togglePause"])
                + hints("Settings", ["showSettings"])
                + hints("Files", ["toggleFileExplorer"])
                + hints("Shortcuts", ["toggleShortcutHints"])),
        ]
        return sections.filter { !$0.hints.isEmpty }
    }
}

@MainActor
final class ShortcutHintsModel: ObservableObject {
    @Published var sections: [ShortcutHintSection] = []
    /// Shown under the shortcuts when Arrow shortcut swipes is on.
    @Published var swipeTip: String?

    static func swipeTip(enabled: Bool, reversed: Bool) -> String? {
        guard enabled else { return nil }
        let tip = "Holding the same keys, swipe with three fingers instead of pressing the arrows."
        return reversed ? tip + " Swipe left for →, up for ↓." : tip
    }
}
