import SwiftUI
import LunaMachine
import LunaDesign

/// The machine's SLA clocks in the look of Settings → Board → Clocks: a row a clock, its glyph and
/// sentence, its duration as the machine writes it ("30m", "4h", "3d", "off"). Nothing new is decided here:
/// the machine's own keys, its own validation (its refusal shown as it comes).
struct MachineClockRow: View {
    let title: String
    let symbol: String
    var subtitle: String? = nil
    /// What is set; nil for none.
    let value: String?
    /// What applies with none set: "Harness's 4h"; nil hides the choice of none.
    var fallback: String? = nil
    let set: (String?) -> Void

    var body: some View {
        SettingsRow(title: title, symbol: symbol, subtitle: subtitle) {
            HStack(spacing: 6) {
                ChatValueMenu(label: title, value: value.map(Self.word) ?? fallback ?? "Off", choices: Self.choices(value: value, fallback: fallback), boxed: true) { set($0.value) }
                    .font(.system(size: 12))
                    .accessibilityLabel(title)
            }
        }
    }

    struct Pick: Hashable { let value: String? }

    /// The usual durations, with the one set if it is another, and none first when something applies with none.
    nonisolated static func choices(value: String?, fallback: String?) -> [(String, Pick)] {
        var list = ProjectChoices.durations
        if let value, !list.contains(value) { list.append(value) }
        let none: [(String, Pick)] = fallback.map { [($0, Pick(value: nil))] } ?? []
        return none + list.map { (word($0), Pick(value: $0)) }
    }

    /// "Off", "4h", "3d": the machine's spelling, "off" capitalised.
    nonisolated static func word(_ duration: String) -> String { duration == "off" ? "Off" : duration }
}
