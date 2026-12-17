# Features/Integrations/Chat

What Slack and Teams share: ChatRules and store, items, parts, Settings.

## Files

### Live/
- `ChatSay.swift` — when the buddy may say a line
- `ChatSorter.swift` — Sort the rest: Apple's on-device model
- `ChatTransport.swift`

### Logic/
- `ChatAsk.swift` — another tool's open item as "same ask" reads it, + ChatAskSource
- `ChatItems.swift` — pure: always-P0 words, floors, your override, snooze times
- `ChatPriority.swift` — + ChatQuietHours
- `ChatRules.swift` — what the chat tools share, Teams' today: VIPs as ChatPerson, matched by each tool's id and across tools by email; always-P0 words; reply clocks
- `ChatSameAsk.swift` — same ask, two tools: links, ticket keys, rare words
- `ChatTriage.swift` — + ChatCategory, ChatSplit, ChatNotice, ChatName

### Settings/
- `ChatSettingsParts.swift` — the rows, tokens, pickers and menus the chat panes share

## Notes carried from the old map

Each block is the old Map entry that described this area; a name in it may now sit in a neighbouring folder of the same feature.

```
    Models/Chat/                ChatRules (what the chat tools share, Teams' today: VIPs as ChatPerson, matched by each tool's id and across tools by
                                email; always-P0 words; reply clocks) + ChatRulesStore (the one value per Mac in defaults, every edit heard
                                by Teams' inbox), ChatPriority (+ ChatQuietHours), ChatTriage (+ ChatCategory,
                                ChatSplit, ChatNotice, ChatName), ChatAsk (another tool's open item as "same ask" reads it, + ChatAskSource)
```

```
    Services/Integrations/Chat/ what the chat tools share (Slack's and Teams'): ChatItems (pure: always-P0 words, floors, your override, snooze times) + ChatWords,
```

```
    Views/Settings/Machine/     Machine<Area>Settings (each area's; Jira's: sites,
                                ChatSay (when the buddy may say a line), ChatSorter (Sort the rest: Apple's on-device model), ChatTransport,
                                ChatSameAsk (same ask, two tools: links, ticket keys, rare words). Teams names no Slack type (ChatBoundaryTests)
```
