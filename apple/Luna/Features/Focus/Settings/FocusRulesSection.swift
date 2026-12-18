import SwiftUI
import LunaDesign

/// Settings → Focus's quiet focus and what gets through it: one list
/// (`FocusRules`).
struct FocusRulesSection: View {
    @Binding var rules: FocusRules

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsSectionHeader(title: "Quiet focus", symbol: "moon")
            SettingsCard {
                SettingsToggleRow(title: "Quiet focus", symbol: "bell.slash",
                                  subtitle: "Approvals and questions wait for your break too; the notch stays shut",
                                  isOn: $rules.quiet)
            }
            SettingsSectionHeader(title: "Lets through", symbol: "door.left.hand.open")
            SettingsCard {
                SettingsRow(title: "An agent blocked", symbol: "hourglass",
                            subtitle: "Held this long, an approval or question opens the notch") {
                    HStack(spacing: 8) {
                        Stepper(value: $rules.blockedMinutes, in: 1...60) {
                            Text("\(rules.blockedMinutes) m").monospacedDigit().frame(width: 40, alignment: .trailing)
                        }
                        .disabled(!rules.blockedAgents)
                        Toggle("An agent blocked", isOn: $rules.blockedAgents).labelsHidden().toggleStyle(.switch).tint(SettingsTheme.accent)
                    }
                }
                SettingsRow(title: "Meetings", symbol: "calendar",
                            subtitle: "This close to a meeting, the notch opens on Today") {
                    HStack(spacing: 8) {
                        Stepper(value: $rules.meetingMinutes, in: 1...30) {
                            Text("\(rules.meetingMinutes) m").monospacedDigit().frame(width: 40, alignment: .trailing)
                        }
                        .disabled(!rules.meetingsSoon)
                        Toggle("Meetings", isOn: $rules.meetingsSoon).labelsHidden().toggleStyle(.switch).tint(SettingsTheme.accent)
                    }
                }
            }
            SettingsFootnote(text: "Every focus holds the buddy's lines. Nothing held is answered or dropped: it waits in the count and shows at your break. A terminal's request still goes back to its terminal when Claude Code stops waiting.")
        }
    }
}
