import SwiftUI

enum SettingsPage: String, CaseIterable, Identifiable {
    case general = "General"
    case windows = "Windows"
    case shortcuts = "Shortcuts"
    case about = "About"

    var id: Self { self }

    var icon: PhosphorIconName {
        switch self {
        case .general: .gearSix
        case .windows: .cardsThree
        case .shortcuts: .keyboard
        case .about: .info
        }
    }

    var color: Color {
        switch self {
        case .general: .gray
        case .windows: .blue
        case .shortcuts: .indigo
        case .about: .gray
        }
    }
}

enum ShortcutPage: String, CaseIterable, Identifiable {
    case navigation = "Navigation"
    case arrange = "Layout"
    case spaces = "Spaces"
    case stagehand = "Stagehand"

    var id: Self { self }
}
