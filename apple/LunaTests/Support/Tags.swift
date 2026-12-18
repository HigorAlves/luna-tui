import Testing

/// One tag for each group of suites that CI leaves out. A suite with no tag is a CI suite:
/// it needs no window, no real process, no shared singleton and no timing, so a new suite
/// runs in CI unless someone tags it. `make app-test-ci` skips every tag below.
extension Tag {
    /// Needs a real window, screen, hotkey or the app's live state.
    @Tag static var ui: Self
    /// Starts a real process or opens a real socket, or waits on real time.
    @Tag static var process: Self
    /// Slow or heavy to run.
    @Tag static var heavy: Self
    /// Draws to PNG files for a person to look at; needs `LUNA_SNAPSHOT_DIR`.
    @Tag static var snapshot: Self
    /// Reads or writes a shared singleton, so it must not run beside other suites.
    @Tag static var serial: Self
}
