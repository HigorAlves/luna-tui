import Foundation

/// Where the design system reads the chosen buddy's theme from.
///
/// The app sets `provider` once at launch to read `IslandState.theme`. It is called
/// inside a view's body, so Observation tracks what it reads and the view redraws
/// when the buddy changes — the same reactivity as reading the state directly.
@MainActor
public enum LunaThemeSource {
    public static var provider: @MainActor () -> BuddyTheme = {
        BuddyTheme.make(seed: "#7C8CFF", floor: 0.08)
    }
    public static var current: BuddyTheme { provider() }
}
