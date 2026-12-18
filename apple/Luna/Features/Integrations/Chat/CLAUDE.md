# Features/Integrations/Chat

What the Inbox and the Harness panes share: priorities, notices, snooze times, the buddy's line rules, Settings parts.

## Files

### Live/
- `ChatSay.swift` — when the buddy may say a line

### Logic/
- `ChatItems.swift` — pure: a text's first line, snooze times
- `ChatPriority.swift` — the four priorities, P0 first
- `ChatTriage.swift` — `ChatNotice`: a line worth saying about one item

### Settings/
- `ChatSettingsParts.swift` — the rows, tokens and menus the Harness panes share
