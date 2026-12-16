import Testing
@testable import Stagehand

@MainActor
@Test func navigationTrustsExactObservedFocusWhenActivationReportsFailure() async {
    let accepted = await LayoutRequestPolicy.navigation.confirmFocus(
        windowID: "target",
        currentFocus: { "target" },
        activate: { false }
    )
    let rejected = await LayoutRequestPolicy.navigation.confirmFocus(
        windowID: "target",
        currentFocus: { "other" },
        activate: { false }
    )

    #expect(accepted == .focused)
    #expect(rejected == .failed)
}

@MainActor
@Test func navigationReportsATargetThatBecameUnavailableInsteadOfFailing() async {
    let minimized = await LayoutRequestPolicy.navigation.confirmFocus(
        windowID: "target",
        currentFocus: { "other" },
        activate: { false },
        unavailability: { .minimized }
    )
    let refused = await LayoutRequestPolicy.navigation.confirmFocus(
        windowID: "target",
        currentFocus: { "other" },
        activate: { false },
        unavailability: { nil }
    )
    let focused = await LayoutRequestPolicy.navigation.confirmFocus(
        windowID: "target",
        currentFocus: { "other" },
        activate: { true },
        unavailability: { .closed }
    )

    #expect(minimized == .unavailable(.minimized))
    #expect(refused == .failed)
    #expect(focused == .focused)
}

@MainActor
@Test func navigationDoesNotActivateAWindowThatAlreadyHoldsFocus() async {
    var activations = 0
    let outcome = await LayoutRequestPolicy.navigation.confirmFocus(
        windowID: "target",
        currentFocus: { "target" },
        activate: { activations += 1; return true }
    )
    #expect(outcome == .focused)
    #expect(activations == 0)
    let parked = await LayoutRequestPolicy.navigation.confirmFocus(
        windowID: "target",
        currentFocus: { "target" },
        activate: { activations += 1; return true },
        isParked: { true }
    )
    #expect(parked == .focused)
    #expect(activations == 1)
}

@MainActor
@Test func navigationDoesNotReadFocusWhenTheDestinationAppIsNotFrontmost() async {
    var focusReads = 0
    let activated = await LayoutRequestPolicy.navigation.confirmFocus(
        windowID: "target",
        currentFocus: { focusReads += 1; return "other" },
        activate: { true },
        mayHoldFocus: { false }
    )
    #expect(activated == .focused)
    #expect(focusReads == 0)
    let refused = await LayoutRequestPolicy.navigation.confirmFocus(
        windowID: "target",
        currentFocus: { focusReads += 1; return "other" },
        activate: { false },
        mayHoldFocus: { false }
    )
    #expect(refused == .failed)
    #expect(focusReads == 0)
    let alreadyFocused = await LayoutRequestPolicy.navigation.confirmFocus(
        windowID: "target",
        currentFocus: { focusReads += 1; return "target" },
        activate: { false },
        mayHoldFocus: { true }
    )
    #expect(alreadyFocused == .focused)
    #expect(focusReads == 1)
}
