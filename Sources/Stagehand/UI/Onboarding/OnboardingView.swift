import AppKit
import Combine
import SwiftUI

struct OnboardingView: View {
    @ObservedObject var model: StagehandModel
    let onComplete: () -> Void
    let onClose: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.windowCornerRadius) private var windowCornerRadius
    @State private var step: OnboardingStep
    @State private var direction = 1
    @State private var hasCompleted = false

    init(
        model: StagehandModel,
        onComplete: @escaping () -> Void,
        onClose: (() -> Void)? = nil,
        initialStep: OnboardingStep = .welcome
    ) {
        self.model = model
        self.onComplete = onComplete
        self.onClose = onClose
        _step = State(initialValue: initialStep)
    }

    var body: some View {
        ZStack {
            OnboardingBackground(step: step)

            VStack(spacing: 0) {
                ZStack {
                    page
                        .id(step)
                        .transition(pageTransition)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()

                footer
            }
            .padding(.top, 34)
            .padding(.horizontal, 34)
            .padding(.bottom, 28)
        }
        .frame(minWidth: OnboardingWindow.contentSize.width, maxWidth: .infinity,
               minHeight: OnboardingWindow.contentSize.height, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: windowCornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: windowCornerRadius, style: .continuous)
                .stroke(StagehandStyle.edge, lineWidth: 1)
        }
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .onChange(of: step) { _, newStep in
            if newStep == .accessibility { model.refreshPermissions() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if step == .accessibility { model.refreshPermissions() }
        }
    }

    @ViewBuilder private var page: some View {
        switch step {
        case .welcome:
            WelcomeOnboardingPage()
        case .overview:
            OverviewOnboardingPage()
        case .accessibility:
            AccessibilityOnboardingPage(model: model)
        case .ready:
            ReadyOnboardingPage()
        }
    }

    private var footer: some View {
        HStack(spacing: 16) {
            if step != .welcome {
                Button("Back", action: goBack)
                    .onboardingButtonStyle(prominent: false)
            } else if let onClose {
                Button("Close", action: onClose)
                    .onboardingButtonStyle(prominent: false)
            } else {
                Color.clear.frame(width: 78, height: 34)
            }

            Spacer()

            HStack(spacing: 6) {
                ForEach(OnboardingStep.allCases, id: \.rawValue) { item in
                    Capsule(style: .continuous)
                        .fill(item == step ? Color.white : .white.opacity(0.25))
                        .frame(width: item == step ? 18 : 6, height: 6)
                        .animation(.easeOut(duration: 0.22), value: step)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Step \(step.rawValue + 1) of \(OnboardingStep.allCases.count)")

            Spacer()

            Button(step == .ready ? "Start Stagehand" : "Continue", action: advance)
                .onboardingButtonStyle(prominent: true)
                .disabled(step == .accessibility && !model.accessibilityGranted)
        }
        .frame(height: 38)
        .transaction { transaction in
            if reduceMotion {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
    }

    private var pageTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        let incoming: Edge = direction > 0 ? .trailing : .leading
        let outgoing: Edge = direction > 0 ? .leading : .trailing
        return .asymmetric(
            insertion: .move(edge: incoming).combined(with: .opacity),
            removal: .move(edge: outgoing).combined(with: .opacity)
        )
    }

    private func advance() {
        guard let next = step.next else {
            guard !hasCompleted else { return }
            hasCompleted = true
            onComplete()
            return
        }
        direction = 1
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.45, dampingFraction: 0.88)) {
            step = next
        }
    }

    private func goBack() {
        guard let previous = step.previous else { return }
        direction = -1
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.45, dampingFraction: 0.88)) {
            step = previous
        }
    }
}

enum OnboardingStep: Int, CaseIterable {
    case welcome
    case overview
    case accessibility
    case ready

    var next: Self? { Self(rawValue: rawValue + 1) }
    var previous: Self? { Self(rawValue: rawValue - 1) }
}
