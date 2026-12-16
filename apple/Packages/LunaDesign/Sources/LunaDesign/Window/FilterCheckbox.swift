import SwiftUI

/// A tick box in the accent: 15 pt, filled with a white check when on.
public struct FilterCheckbox: View {
    let on: Bool
    public init(on: Bool) { self.on = on }
    public var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(on ? SettingsTheme.accent : .clear)
            if on {
                Image(systemName: "checkmark").font(.system(size: 8.5, weight: .heavy)).foregroundStyle(SettingsTheme.onAccent)
            } else {
                RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.primary.opacity(0.25), lineWidth: 1.5)
            }
        }
        .frame(width: 15, height: 15)
    }
}
