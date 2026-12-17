import SwiftUI

/// The checks state as a small glyph; color and shape together.
public struct ChecksGlyph: View {
    public enum State: Equatable, Sendable { case passing, failing, running, none }
    public let checks: State

    public init(checks: State) {
        self.checks = checks
    }

    public var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(Color(hex: color))
            .frame(width: 12)
            .accessibilityLabel(label)
    }

    private var symbol: String {
        switch checks {
        case .passing: "checkmark.circle.fill"
        case .failing: "xmark.circle.fill"
        case .running: "clock.fill"
        case .none:    "circle"
        }
    }
    private var color: String {
        switch checks {
        case .passing: "#14C37C"
        case .failing: StateInk.error
        case .running: StateInk.approval
        case .none:    "#6E7276"
        }
    }
    private var label: String {
        switch checks {
        case .passing: "Checks passing"
        case .failing: "Checks failing"
        case .running: "Checks running"
        case .none:    "No checks"
        }
    }
}
