import SwiftUI
import LunaDesign

/// The question at Start on a ticket that looks big for Apple Intelligence
/// (`HarnessApple.dc.html` panel 3): the ticket, the reasons, "Start on
/// Apple anyway" (plain) and "Run on <offer>" (primary). Never a block: the
/// user's Mac, the user's call. It shows `RunController.gateQuestion` (via
/// `appleQuestion`); its two buttons answer it, from the click only.
struct AppleStartSheet: View {
    let question: AppleStartQuestion
    let onAnyway: () -> Void
    let onOffer: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(HarnessInk.amberGlyph(scheme))
                        .frame(width: 28, height: 28)
                        .background(HarnessInk.amberWash(scheme), in: .rect(cornerRadius: 8, style: .continuous))
                        .accessibilityHidden(true)
                    Text(question.title).font(.system(size: 14, weight: .bold))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.bottom, 6)
                Text(question.ticket).font(.system(size: 12)).foregroundStyle(.secondary).padding(.bottom, 8)
                ForEach(question.reasons, id: \.self) { reason in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•").foregroundStyle(HarnessInk.amberGlyph(scheme)).accessibilityHidden(true)
                        Text(reason).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.system(size: 12)).padding(.vertical, 3)
                }
                HarnessLearnMoreLink(label: "What each is good at").padding(.top, 6)
            }
            .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 6)
            HStack(spacing: 8) {
                Button(AppleStartQuestion.anyway, action: onAnyway)
                    .buttonStyle(InspectorButtonStyle(tone: .plain, height: 28, size: 12.5, ink: .secondary))
                Spacer(minLength: 0)
                Button(AppleStartQuestion.runOn(question.offer), action: onOffer)
                    .buttonStyle(InspectorButtonStyle(tone: .primary, height: 28, size: 12.5))
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
        }
        .frame(width: 440)
        .background(SettingsTheme.page)
        .tint(SettingsTheme.accent)
    }
}
