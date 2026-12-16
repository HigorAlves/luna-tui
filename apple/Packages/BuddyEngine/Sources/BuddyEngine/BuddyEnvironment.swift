import Foundation

/// What a buddy's look is made of, handed in by the app: the state cue, the body tint
/// and the user's colour overrides for each buddy.
public struct BuddyLook: Sendable {
    public var stateCue: StateCue
    public var tintBody: Bool
    public var palettes: [BuddyID: [String: String]]

    public init(stateCue: StateCue, tintBody: Bool, palettes: [BuddyID: [String: String]]) {
        self.stateCue = stateCue
        self.tintBody = tintBody
        self.palettes = palettes
    }
}

/// The two facts the moments read from the app, set once by the app when its state exists.
@MainActor
public enum BuddyEnvironment: Sendable {
    /// Luna's own body colour the user set for `key` ("top", "bottom"), if any.
    public static var lunaColor: @MainActor (String) -> String? = { _ in nil }
    /// Plays the named sound (the app's `SoundEngine`); silent until the app sets it.
    public static var playSound: @MainActor (String) -> Void = { _ in }
    /// The name of the file dropped on the island, for the pixel buddy's terminal.
    public static var droppedFileName: @MainActor () -> String = { "file" }
}
