import SwiftUI

/// What a Markdown reply asks of the app: links found in it, opened from a click, and a shell
/// fence typed into the user's terminal. The app sets these once at launch; with none, a reply
/// has no links and no Run in terminal.
@MainActor
public enum MarkdownHooks {
    /// The links of a finished reply's runs, by run text, for a session's folder.
    public static var linkRuns: (MarkdownDocument, String, URL) -> [String: AttributedString] = { _, _, _ in [:] }
    /// Opens a link from a click in a session's folder; false leaves it to the system.
    public static var openLink: (URL, URL) -> Bool = { _, _ in false }
    /// Whether a fence in this language can be typed into a terminal.
    public static var terminalOffers: (String?) -> Bool = { _ in false }
    /// The command a fence would type, if any.
    public static var terminalCommand: (String, String?) -> String? = { _, _ in nil }
    /// Types the command into the terminal in the folder; never runs it.
    public static var runInTerminal: (String, URL) -> Void = { _, _ in }
}
