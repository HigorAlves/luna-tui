import SwiftUI
import AppKit
import LunaDesign

/// Settings → General: the running app's icon, one card per mark.
struct AppIconPicker: View {
    @Binding var selection: AppIconChoice

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsSectionHeader(title: "App icon", symbol: "app.badge")
            HStack(spacing: 10) {
                ForEach(AppIconChoice.allCases, id: \.self) { choice in
                    SettingsSelectionCard(isSelected: selection == choice, action: { selection = choice }) {
                        VStack(spacing: 6) {
                            if let image = AppIcons.image(for: choice) {
                                Image(nsImage: image)
                                    .resizable()
                                    .frame(width: 56, height: 56)
                            }
                            Text(choice.displayName)
                                .font(.system(size: 12, weight: .medium))
                        }
                    }
                    .accessibilityLabel("\(choice.displayName) app icon")
                }
            }
            SettingsFootnote(text: "Shows in the Dock and the app switcher while a Luna window is open, and in About. Finder and Launchpad always show Eclipse: macOS can't change an app's own icon.")
        }
    }
}
