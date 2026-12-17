import Foundation

/// The state colours: the same for every buddy, never replaced by a theme.
/// Written out so drawing never works them out; `StatePalette` (in the app) is where they come from.
public enum StateInk {
    public static let working = "#50ABFB"
    public static let thinking = "#B888FA"
    public static let searching = "#8D9BFF"
    public static let approval = "#D69715"
    public static let question = "#15B9CC"
    public static let error = "#FB7570"
    public static let finished = "#14C37C"
    public static let ratelimit = "#F38230"
    public static let dizzy = "#EE74B3"
    public static let idle = "#A0A5AC"
}
