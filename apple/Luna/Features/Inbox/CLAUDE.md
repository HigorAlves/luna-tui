# Features/Inbox

The Inbox: the queue, NeedsYou, the visit, the deck, the notch's Inbox views, the window's Inbox and the chat inbox parts.

## Files

### Island/
- `InboxDigestStrip.swift` — the machine's digest over the card and Home's Up next: Open ↗, ✕ marks it seen
- `InboxIslandView.swift` — .inbox: the stories bar and one card at a time
- `NotchInboxCard.swift` — the card any kind is drawn as, queued or docked in a session; ApprovalCommand, NotchInboxStrip: a P0 riding along, NotchInboxLink
- `NotchInboxRow.swift` — one line, one action: the Chat's rows

### Live/
- `InboxFacts.swift` — Inbox's facts and Up next read from what Luna knows now (runs, held requests, the queue, the pulls)
- `InboxMachineOpening.swift` — InboxMachine's live reads and Open: an item where it is acted on
- `InboxSlackAsks.swift` — SlackInbox as a chat ask source, and the other chat tool beside a tab
- `InboxDeck.swift`
- `InboxNeeds.swift` — what needs you, cached once per change: the badge's, the header's, Up next's
- `InboxSay.swift` — its notices, the buddy's line, each once

### Logic/
- `Inbox.swift` — pure: what this Mac holds for you on the machine's board, the counts, the old view; its live facts from RunController and HookServer's queuemachine'spull requests
- `InboxChat.swift` — what the two share, pure: badge, clock, tile colour, groups, the next row, times, Make a ticket or Open ticket, snooze rows, the sidebar's foot, the keys
- `InboxMachine.swift` — what the Luna machine lists, in both builds; who reads what, the splits, where each item opens, the digest's line, marks, approve all
- `InboxMachineVerbs.swift` — what is asked first
- `InboxQueue.swift` — the notch's Inbox, pure: every source's entries in one queue, their words, buttons and keys
- `InboxQueueMachine.swift`
- `InboxSlack.swift` — Slack's tab, pure: its InboxMachine (what the Luna machine lists, in both builds; who reads what, the splits, where each item opens, the digest's line, marks, approve all) + InboxMachineVerbs (what is asked first) + InboxSay (its notices, the buddy's line, each once), count and red, the groups and rows' words, the thread's, the reply box, the foot's offers, snooze rows, the sidebar's line, the machine's ticket; InboxSlackPane, the tab's state in memory
- `InboxSlackAsks.swift` — the machine's Slack items and inbox as Teams' other tool: `InboxChat.sameAskSource`
- `InboxTeams.swift` — Teams' tab, pure: the same, plus the segment's counts, the post's layout, same ask in two tools and its links, the other tool as a ChatAskSource; InboxTeamsPane
- `InboxVisit.swift` — one visit: the stories bar, the card up, what you did, Inbox zero's words
- `NeedsYou.swift` — what needs you, summed: the Inbox's queue counted, for the rung, the header, the Inbox dot

### Window/
- `InboxChatParts.swift` — ChatAvatar, ChatPriorityBadge, ChatClockPill, ChatGroupHeader, ChatListRow, ChatMessageRow, ChatThreadHeader, ChatReplyBox, ChatFoot, ChatOfflineCard, ChatListNote, ChatUndoToast
- `InboxDigestView.swift` — DigestView's groups
- `InboxExtraTab.swift` — another source's tab and its keys
- `InboxMachineView.swift` — the Inbox while the machine works it out: the digest's strip, the source chips, the stream's lanes and the picked row's pane, the registry's keys, InboxResultsCard
- `InboxPane.swift` — the Inbox's pane as five layers: the decision with its verbs once, what each verb does, the facts, the evidence of its kind (a plan, what a run said, a pull request's checks, review, merge, threads and files), and a context rail with properties and a quiet Activity; the column is 780 to 880 pt, the rail beside it from 1100 pt; `InboxMachine.layers` words it, derived in the app
- `InboxSlackView.swift` — the Inbox study's Slack screen: the list, the thread, the reply box, the foot; SlackOfflineCard
- `InboxTeamsView.swift` — the study's "Inbox → Teams": the list with Teams' flags, the post with its replies under a rule or the chat, the same-ask band, the reply box, the foot; InboxTeamsKindChip, InboxTeamsSegment
- `SlackMachineSheets.swift` — the machine's Slack: a ticket from a thread, its watches and a new one

## Notes carried from the old map

Each block is the old Map entry that described this area; a name in it may now sit in a neighbouring folder of the same feature.

```
    Models/InboxQueueMachine    the machine's items as the notch's queue takes them, pure: their kind, label, meta, buttons, the machine's reason
```

```
    Views/Island/Inbox/         the Inbox tab: InboxIslandView (.inbox: the stories bar and one card at a time) + InboxZeroView (.inboxZero),
                                NotchInboxCard (the card any kind is drawn as, queued or docked in a session; ApprovalCommand,
                                NotchInboxStrip: a P0 riding along, NotchInboxLink), NotchInboxRow (one line, one action: the Chat's rows)
                                InboxDigestStrip (the machine's digest over the card and Home's Up next: Open ↗, ✕ marks it seen)
```
