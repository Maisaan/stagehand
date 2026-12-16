import SwiftUI

struct OnboardingBackground: View {
    static let base = (red: 0.025, green: 0.03, blue: 0.045)
    let step: OnboardingStep
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Color(red: Self.base.red, green: Self.base.green, blue: Self.base.blue)

            Circle()
                .fill(color.opacity(0.48))
                .frame(width: 430, height: 430)
                .blur(radius: 90)
                .offset(x: reduceMotion ? 0 : xOffset, y: -245)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.65), value: step)

            Circle()
                .fill(Color(red: 0.10, green: 0.48, blue: 0.95).opacity(0.2))
                .frame(width: 360, height: 360)
                .blur(radius: 100)
                .offset(x: -230, y: 295)

            LinearGradient(
                colors: [.white.opacity(0.04), .clear, .black.opacity(0.25)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        .ignoresSafeArea()
    }

    private var color: Color {
        switch step {
        case .welcome: Color(red: 0.34, green: 0.22, blue: 0.96)
        case .overview: Color(red: 0.04, green: 0.55, blue: 0.95)
        case .accessibility: Color(red: 0.14, green: 0.42, blue: 0.96)
        case .ready: Color(red: 0.05, green: 0.72, blue: 0.55)
        }
    }

    private var xOffset: CGFloat {
        switch step {
        case .welcome: -190
        case .overview: 190
        case .accessibility: 50
        case .ready: -20
        }
    }
}
