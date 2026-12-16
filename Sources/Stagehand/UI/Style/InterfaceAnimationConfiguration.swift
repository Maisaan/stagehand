
struct InterfaceAnimationConfiguration: Equatable {
    static let `default` = Self(
        hudEnterDuration: 0.14,
        hudExitDuration: 0.26,
        attachedHUDTravel: 10,
        floatingHUDTravel: 6,
        hiddenHUDScale: 0.98,
        feedbackDuration: 0.08,
        pressedScale: 0.9,
        focusRevealDuration: 0.16,
        focusRevealOpacity: 0
    )

    let hudEnterDuration: Double
    let hudExitDuration: Double
    let attachedHUDTravel: Double
    let floatingHUDTravel: Double
    let hiddenHUDScale: Double
    let feedbackDuration: Double
    let pressedScale: Double
    let focusRevealDuration: Double
    let focusRevealOpacity: Double
}
