import SwiftUI
import AppKit

/// Another source's tab in the Inbox, beside the board's four: its tab
/// (label, glyph, count of what needs you), what it shows, and its keys
/// while it shows (the Inbox stays the one key owner). Slack's is one
/// (`InboxSlackView`), Teams' another (`InboxTeamsView`); the board's own
/// items never land in them.
struct InboxExtraTab: Identifiable {
    let tab: Inbox.Tab
    let content: () -> AnyView
    /// A key while the tab shows: true when it acted.
    var onKey: (BoardKeys.Key, EventModifiers) -> Bool = { _, _ in false }
    /// On the tab row's right while the tab shows: Teams' All · Chats · Channels · Meetings.
    var accessory: (() -> AnyView)? = nil
    /// Its own keys, from the registry: the Inbox takes neither the focus nor a key while it shows.
    var ownsKeys = false
    var id: String { tab.id }
}
