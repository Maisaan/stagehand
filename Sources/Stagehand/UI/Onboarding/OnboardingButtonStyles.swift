import SwiftUI

extension View {
    @ViewBuilder
    func onboardingButtonStyle(prominent: Bool) -> some View {
        if #available(macOS 26, *) {
            if prominent {
                buttonStyle(.glassProminent).controlSize(.large).frame(minWidth: 112)
            } else {
                buttonStyle(.glass).controlSize(.large).frame(minWidth: 78)
            }
        } else if prominent {
            buttonStyle(OnboardingPrimaryButtonStyle())
        } else {
            buttonStyle(OnboardingSecondaryButtonStyle())
        }
    }
}

private struct OnboardingPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 18)
            .frame(minWidth: 112, minHeight: 34)
            .background(
                LinearGradient(
                    colors: [Color(red: 0.18, green: 0.55, blue: 1), Color(red: 0.12, green: 0.38, blue: 0.94)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .opacity(configuration.isPressed ? 0.72 : 1),
                in: Capsule()
            )
            .opacity(isEnabled ? 1 : 0.42)
            .overlay { Capsule().stroke(.white.opacity(0.22), lineWidth: 1) }
            .shadow(color: .black.opacity(0.24), radius: 5, y: 2)
            .contentShape(Capsule())
    }
}

private struct OnboardingSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.white.opacity(configuration.isPressed ? 0.55 : 0.82))
            .padding(.horizontal, 17)
            .frame(minWidth: 78, minHeight: 34)
            .background(.white.opacity(configuration.isPressed ? 0.05 : 0.09), in: Capsule())
            .overlay { Capsule().stroke(.white.opacity(0.12), lineWidth: 1) }
            .contentShape(Capsule())
    }
}
