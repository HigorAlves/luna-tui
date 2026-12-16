import SwiftUI
import LunaDesign

/// Settings → Focus's quiet focus and what gets through it: one list
/// (`FocusRules`). The VIPs and the always-P0 words are Slack's and Teams'
/// (`ChatRulesStore`): shown here, edited in their panes.
struct FocusRulesSection: View {
    @Binding var rules: FocusRules
    var chat: ChatRulesStore = .shared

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
                SettingsToggleRow(title: "P0 messages", symbol: "exclamationmark.bubble",
                                  subtitle: words(chat.rules.alwaysP0.count, "always-P0 word"), isOn: $rules.p0Messages)
                SettingsToggleRow(title: "VIPs", symbol: "star",
                                  subtitle: words(chat.rules.vips.count, "VIP"), isOn: $rules.vips)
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
            SettingsFootnote(text: "Every focus holds the buddy's lines. Nothing held is answered or dropped: it waits in the count and shows at your break. A terminal's request still goes back to its terminal when Claude Code stops waiting. The VIPs and P0 words are Teams'.")
        }
    }

    private func words(_ n: Int, _ noun: String) -> String {
        n == 0 ? "None set in Teams yet" : "\(n) \(noun)\(n == 1 ? "" : "s") in Teams"
    }
}
