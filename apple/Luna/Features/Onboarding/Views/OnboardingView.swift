#if !APPSTORE
import SwiftUI
import LunaDesign
import AppKit

/// The first-run window: one centred card per step, Back and Continue
/// throughout, "Skip for now" on the first (`docs/design/onboarding/onboarding-page.html`).
/// The buddy's theme colours it, as it does Settings.
struct OnboardingView: View {
    @Bindable var state: IslandState
    var record: OnboardingRecord = .live
    var probe: OnboardingPermissionProbe = .live()
    var onFinish: (OnboardingOutcome) -> Void = { _ in }

    @State private var flow: OnboardingFlow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let size = CGSize(width: 760, height: 580)

    init(state: IslandState, record: OnboardingRecord = .live, probe: OnboardingPermissionProbe = .live(),
         at step: OnboardingStep? = nil, onFinish: @escaping (OnboardingOutcome) -> Void = { _ in }) {
        self.state = state
        self.record = record
        self.probe = probe
        self.onFinish = onFinish
        _flow = State(initialValue: OnboardingFlow(at: step ?? record.step))
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                switch flow.step {
                case .welcome:     WelcomeStep(state: state)
                case .personalize: PersonalizeStep(state: state)
                case .agents:      AgentsStep(state: state)
                case .permissions: PermissionsStep(probe: probe)
                case .done:        DoneStep(state: state)
                }
            }
            .id(flow.step)
            .transition(.opacity)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            footer
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(SettingsTheme.page)
        .tint(SettingsTheme.accent)
        .animation(Motion.fade(reduceMotion), value: flow.step)
        .onChange(of: flow.step) { _, step in
            record.step = step
            if step != .permissions { probe.hide() }
        }
    }

    private var footer: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                if flow.canGoBack {
                    Button { flow.back() } label: {
                        Image(systemName: "arrow.left").font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(SettingsTheme.accent)
                            .frame(width: 30, height: 30)
                            .background(SettingsTheme.card, in: .circle)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain).accessibilityLabel("Back")
                }
                Button(action: advance) {
                    HStack(spacing: 6) {
                        Text(flow.isLast ? "Open the notch" : "Continue")
                        if !flow.isLast { Image(systemName: "arrow.right") }
                    }
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 18).frame(height: 32)
                    .background(SettingsTheme.accent, in: .capsule)
                    .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.defaultAction)
            }
            if flow.canSkip {
                Button("Skip for now") { finish(.skipped) }
                    .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(SettingsTheme.accent)
            } else {
                dots
            }
        }
        .padding(.bottom, 26).padding(.top, 8)
    }

    private var dots: some View {
        HStack(spacing: 6) {
            ForEach(OnboardingStep.allCases, id: \.rawValue) { s in
                Circle().fill(s == flow.step ? SettingsTheme.accent : Color.primary.opacity(0.15)).frame(width: 6, height: 6)
            }
        }
        .accessibilityElement().accessibilityLabel("Step \(flow.position) of \(OnboardingFlow.count)")
    }

    private func advance() {
        if flow.isLast { finish(.completed) } else { flow.next() }
    }

    private func finish(_ outcome: OnboardingOutcome) {
        probe.hide()
        record.outcome = outcome
        onFinish(outcome)
    }
}
#endif
