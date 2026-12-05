import AppKit
import SwiftUI
import QuartzCore
import StagehandCore
import StagehandPlatform

/// Where the card says the keyboard is: a desktop panel at one end of the ribbon, or a space with no windows.
enum DesktopCardPlace: Equatable {
    case start, end, emptySpace
}

struct DesktopCardContent: Equatable {
    static let height: CGFloat = 66
    static let padding: CGFloat = 8
    static let trailingPadding: CGFloat = 12
    static let spaceTileSide = height - padding * 2
    static let tileSpacing: CGFloat = 10
    private static let itemWidth: CGFloat = 32
    private static let itemSpacing: CGFloat = 4

    let spaceNumber: Int
    let tiles: [AppBarTile]
    let place: DesktopCardPlace

    /// Nil while a window of the space has focus.
    init?(space: SpaceState, spaceIndex: Int, records: [String: WindowRecord]) {
        if space.tiles.isEmpty {
            place = .emptySpace
        } else if let edge = space.focusedEdge {
            place = edge == .start ? .start : .end
        } else {
            return nil
        }
        spaceNumber = spaceIndex + 1
        tiles = NavigationHUDModel.tiles(of: space, records: records)
    }

    var panelSlotCount: Int { place == .emptySpace ? 1 : 2 }

    var width: CGFloat {
        let windowCount = tiles.reduce(0) { $0 + $1.windows.count }
        let items = CGFloat(windowCount + panelSlotCount)
        let gaps = CGFloat(max(0, tiles.count + panelSlotCount - 1))
        return Self.padding + Self.spaceTileSide + Self.tileSpacing + Self.trailingPadding
            + items * Self.itemWidth + gaps * Self.itemSpacing
    }

    var label: String { place == .emptySpace ? "Empty space" : "Desktop" }
}

@MainActor
final class DesktopCardModel: ObservableObject {
    @Published var content: DesktopCardContent
    @Published var spaceColor: NSColor
    @Published var reduceMotion = false
    var onFocusWindow: ((String) -> Void)?

    init(content: DesktopCardContent, spaceColor: NSColor) {
        self.content = content
        self.spaceColor = spaceColor
    }
}

/// One card per display whose shown space has its keyboard on a desktop panel or is empty.
/// Cards sit just above the desktop icons, so windows always cover them, and appear at once
/// when the ribbon motion ends, never during it.
@MainActor
final class DesktopCards {
    private struct Card {
        let panel: OverlayPanel
        let model: DesktopCardModel
        var spaceIndex: Int
        var generation: UInt64 = 0
        var isLeaving = false
    }

    static let level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
    private static let screenMargin: CGFloat = 32

    private var cards: [CGDirectDisplayID: Card] = [:]
    private let reduceMotion: () -> Bool
    private let configuration = InterfaceAnimationConfiguration.default
    /// The space index is set for a card on a display other than the focused one.
    var onFocusWindow: ((String, Int?) -> Void)?
    var spaceColor: (Int) -> NSColor = { _ in BorderView.defaultColor }

    init(reduceMotion: @escaping () -> Bool) {
        self.reduceMotion = reduceMotion
    }

    func refreshSpaceColors() {
        for card in cards.values { updateColor(of: card) }
    }

    private func updateColor(of card: Card) {
        let color = spaceColor(card.spaceIndex)
        if !card.model.spaceColor.isEqual(color) { card.model.spaceColor = color }
    }

    /// Fades out every card whose display will no longer show the same card.
    func fadeOut(keeping wanted: [CGDirectDisplayID: DesktopCardContent]) {
        for (number, card) in cards where card.panel.isVisible && !card.isLeaving
            && wanted[number] != card.model.content {
            leave(number)
        }
    }

    func settle(_ wanted: [(display: NavigationDisplay, content: DesktopCardContent)]) {
        let wantedNumbers = Set(wanted.map(\.display.number))
        for number in cards.keys where !wantedNumbers.contains(number) { leave(number) }
        for (display, content) in wanted {
            guard let screen = NSScreen.screen(displayNumber: display.number) else { continue }
            show(content, on: screen, display: display)
        }
    }

    func orderOutAll() {
        for number in cards.keys {
            cards[number]?.generation &+= 1
            cards[number]?.isLeaving = false
        }
        let visible = cards.values.map(\.panel).filter(\.isVisible)
        guard !visible.isEmpty else { return }
        MainThreadActivity.during("desktopCard orderOut") { visible.forEach { $0.orderOut(nil) } }
    }

    /// Closes the panels so the next card is created on the current native Desktop.
    func release() {
        orderOutAll()
        cards.values.forEach { $0.panel.close() }
        cards = [:]
    }

    private func frame(for content: DesktopCardContent, on screen: NSScreen) -> CGRect {
        let visible = screen.visibleFrame
        let width = min(content.width, max(1, visible.width - Self.screenMargin * 2)).rounded()
        return CGRect(x: (visible.midX - width / 2).rounded(), y: (visible.midY - DesktopCardContent.height / 2).rounded(),
                      width: width, height: DesktopCardContent.height)
    }

    private func card(for display: NavigationDisplay, content: DesktopCardContent) -> Card {
        if let card = cards[display.number] { return card }
        let model = DesktopCardModel(content: content, spaceColor: spaceColor(display.spaceIndex))
        let panel = OverlayPanel(level: Self.level)
        let hosting = FirstMouseHostingView(rootView: DesktopCardView(model: model))
        hosting.sizingOptions = []
        hosting.wantsLayer = true
        panel.contentView = hosting
        panel.hasShadow = false
        panel.ignoresMouseEvents = false
        let card = Card(panel: panel, model: model, spaceIndex: display.spaceIndex)
        cards[display.number] = card
        return card
    }

    private func show(_ content: DesktopCardContent, on screen: NSScreen, display: NavigationDisplay) {
        var card = card(for: display, content: content)
        let spaceIndex = display.isFocused ? nil : display.spaceIndex
        card.model.onFocusWindow = { [weak self] id in self?.onFocusWindow?(id, spaceIndex) }
        card.model.reduceMotion = reduceMotion()
        card.spaceIndex = display.spaceIndex
        updateColor(of: card)
        if card.model.content != content { card.model.content = content }
        let target = frame(for: content, on: screen)
        if card.panel.frame != target {
            MainThreadActivity.during("desktopCard setFrame") { card.panel.setFrame(target, display: false) }
        }
        let wasShown = card.panel.isVisible && !card.isLeaving
        card.generation &+= 1
        card.isLeaving = false
        cards[display.number] = card
        guard !wasShown, let layer = card.panel.contentView?.layer else { return }
        setOpacity(layer, to: 1)
        if !card.panel.isVisible {
            MainThreadActivity.during("desktopCard orderFront") { card.panel.orderFrontRegardless() }
        }
    }

    private func leave(_ number: CGDirectDisplayID) {
        guard var card = cards[number], card.panel.isVisible, !card.isLeaving,
              let layer = card.panel.contentView?.layer else { return }
        card.generation &+= 1
        card.isLeaving = true
        cards[number] = card
        let generation = card.generation
        let duration = configuration.hudExitDuration
        fade(layer, to: 0, duration: duration)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard let self, let card = self.cards[number], card.generation == generation, card.isLeaving else { return }
            MainThreadActivity.during("desktopCard orderOut") { card.panel.orderOut(nil) }
            self.cards[number]?.isLeaving = false
        }
    }

    private func setOpacity(_ layer: CALayer, to opacity: Float) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = opacity
        CATransaction.commit()
        layer.removeAnimation(forKey: "desktopCardOpacity")
    }

    private func fade(_ layer: CALayer, to opacity: Float, duration: Double) {
        let current = layer.presentation()?.opacity ?? layer.opacity
        setOpacity(layer, to: opacity)
        guard !reduceMotion() else { return }
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = current
        animation.toValue = opacity
        animation.duration = duration
        animation.timingFunction = RibbonAnimationCurve.easeOut.mediaTimingFunction
        layer.add(animation, forKey: "desktopCardOpacity")
    }
}

private struct DesktopCardView: View {
    @ObservedObject var model: DesktopCardModel

    var body: some View {
        let content = model.content
        let shape = RoundedRectangle(cornerRadius: 15)
        HStack(spacing: DesktopCardContent.tileSpacing) {
            spaceTile(number: content.spaceNumber)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    if content.place != .emptySpace { panelSlot(selected: content.place == .start) }
                    ForEach(content.tiles) { tile in
                        if tile.windows.count == 1, let window = tile.windows.first {
                            windowButton(window)
                        } else {
                            HStack(spacing: 0) { ForEach(tile.windows) { windowButton($0) } }
                                .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 11))
                        }
                    }
                    panelSlot(selected: content.place != .start)
                }
            }
            .defaultScrollAnchor(content.place == .start ? .leading : .trailing)
            .frame(height: 32)
        }
        .padding(.leading, DesktopCardContent.padding)
        .padding(.trailing, DesktopCardContent.trailingPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.075).opacity(0.97), in: shape)
        .overlay { shape.stroke(.white.opacity(0.12), lineWidth: 1) }
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Space \(content.spaceNumber), \(content.label)")
    }

    private func spaceTile(number: Int) -> some View {
        let color = model.spaceColor
        let ink: Color = color.isLight ? .black : .white
        return VStack(spacing: 3) {
            Text("SPACE")
                .font(.system(size: 7.5, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(ink.opacity(0.6))
            Text("\(number, format: .number.precision(.integerLength(2)))")
                .font(.system(size: 20, weight: .bold, design: .monospaced))
                .foregroundStyle(ink)
        }
        .frame(width: DesktopCardContent.spaceTileSide, height: DesktopCardContent.spaceTileSide)
        .background(Color(nsColor: color), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityHidden(true)
    }

    private func panelSlot(selected: Bool) -> some View {
        let color = Color(nsColor: model.spaceColor)
        return Image(systemName: "display")
            .font(.system(size: 16, weight: .regular))
            .foregroundStyle(.white.opacity(selected ? 1 : 0.5))
            .frame(width: 32, height: 32)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(color.opacity(0.25))
                        .overlay { RoundedRectangle(cornerRadius: 10).stroke(color.opacity(0.8), lineWidth: 1) }
                }
            }
            .accessibilityHidden(true)
    }

    private func windowButton(_ window: WindowRecord) -> some View {
        Button { model.onFocusWindow?(window.id) } label: {
            AppIcon(bundleIdentifier: window.bundleIdentifier, size: 24).padding(4)
        }
        .buttonStyle(ResponsiveButtonStyle(reduceMotion: model.reduceMotion,
                                           configuration: .default))
        .help(window.title.isEmpty ? window.appName : "\(window.appName): \(window.title)")
        .accessibilityLabel("Focus \(window.appName)\(window.title.isEmpty ? "" : ", \(window.title)")")
    }
}

private extension NSColor {
    var isLight: Bool {
        guard let rgb = usingColorSpace(.sRGB) else { return true }
        return 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent > 0.5
    }
}
