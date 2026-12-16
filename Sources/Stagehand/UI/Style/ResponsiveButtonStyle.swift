import SwiftUI

extension RibbonAnimationCurve {
    func animation(duration: Double) -> SwiftUI.Animation {
        .timingCurve(x1, y1, x2, y2, duration: duration)
    }
}

struct ResponsiveButtonStyle: ButtonStyle {
    let reduceMotion: Bool
    let configuration: InterfaceAnimationConfiguration

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(
                configuration.isPressed && !reduceMotion
                    ? self.configuration.pressedScale
                    : 1
            )
            .animation(
                reduceMotion ? nil : RibbonAnimationCurve.ease.animation(
                    duration: self.configuration.feedbackDuration
                ),
                value: configuration.isPressed
            )
    }
}
