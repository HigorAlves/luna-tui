import Foundation

/// Settings → Snapping → Behaviour's app rules: where an app's new windows
/// go. A rule places a window once and never again, so the user can move it
/// afterwards without Luna putting it back.
struct AppRule: Codable, Equatable, Identifiable, Sendable {

    /// Where the window lands: a grid frame, and the command it came from when
    /// it was picked from the palette's zones, for its label.
    struct Target: Codable, Hashable, Sendable {
        var frame: GridFrame
        var command: SnapCommand.ID?
    }

    enum Display: Codable, Hashable, Sendable {
        /// The display the window opened on.
        case windowsOwn
        /// A display by its name (`NSScreen.localizedName`); the window's own
        /// when that display is not connected.
        case named(String)
    }

    enum When: String, Codable, CaseIterable, Hashable, Sendable {
        case everyNewWindow
        /// Only the first window after the app launches.
        case firstWindow
    }

    var id = UUID()
    var bundleId: String
    var appName: String
    var target: Target
    var display: Display
    var when: When
}

enum AppRules {

    /// The rule for a new window of `bundleId`, if one applies. With two rules
    /// for one app the last added decides, even when it says no: rules are
    /// edited by adding, so the newest is what the user meant.
    static func match(_ rules: [AppRule], bundleId: String, firstWindowSinceLaunch: Bool) -> AppRule? {
        guard let rule = rules.last(where: { $0.bundleId == bundleId }) else { return nil }
        switch rule.when {
        case .everyNewWindow: return rule
        case .firstWindow:    return firstWindowSinceLaunch ? rule : nil
        }
    }
}
