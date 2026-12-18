# Features/Inbox

The Inbox: the queue, NeedsYou, the visit, the deck, the notch's Inbox views, and the window's Inbox.

## Files

### Island/
- `InboxDigestStrip.swift` — the machine's digest over the card and Home's Up next: Open ↗, ✕ marks it seen
- `InboxIslandView.swift` — .inbox: the stories bar and one card at a time
- `NotchInboxCard.swift` — the card any kind is drawn as, queued or docked in a session; ApprovalCommand, NotchInboxLink
- `NotchInboxRow.swift` — one line, one action: the Chat's rows

### Live/
- `InboxFacts.swift` — Inbox's facts and Up next read from what Luna knows now (runs, held requests, the queue, the pulls)
- `InboxMachineOpening.swift` — InboxMachine's live reads and Open: an item where it is acted on
- `InboxDeck.swift`
- `InboxNeeds.swift` — what needs you, cached once per change: the badge's, the header's, Up next's
- `InboxSay.swift` — its notices, the buddy's line, each once

### Logic/
- `Inbox.swift` — pure: what this Mac holds for you on the machine's board, the counts, the old view; its live facts from RunController and HookServer's queuemachine'spull requests
- `InboxChat.swift` — pure: the priority's badge and snooze rows
- `InboxMachine.swift` — what the Luna machine lists, in both builds; who reads what, the splits, where each item opens, the digest's line, marks, approve all
- `InboxMachineVerbs.swift` — what is asked first
- `InboxQueue.swift` — the notch's Inbox, pure: every source's entries in one queue, their words, buttons and keys
- `InboxQueueMachine.swift`
- `InboxVisit.swift` — one visit: the stories bar, the card up, what you did, Inbox zero's words
- `NeedsYou.swift` — what needs you, summed: the Inbox's queue counted, for the rung, the header, the Inbox dot

### Window/
- `InboxChatParts.swift` — ChatPriorityBadge, ChatUndoToast
- `InboxDigestView.swift` — DigestView's groups
- `InboxMachineView.swift` — the Inbox while the machine works it out: the digest's strip, the source chips, the stream's lanes and the picked row's pane, the registry's keys, InboxResultsCard
- `InboxPane.swift` — the Inbox's pane as five layers: the decision with its verbs once, what each verb does, the facts, the evidence of its kind (a plan, what a run said, a pull request's checks, review, merge, threads and files), and a context rail with properties and a quiet Activity; the column is 780 to 880 pt, the rail beside it from 1100 pt; `InboxMachine.layers` words it, derived in the app

## Notes carried from the old map

Each block is the old Map entry that described this area; a name in it may now sit in a neighbouring folder of the same feature.

```
    Models/InboxQueueMachine    the machine's items as the notch's queue takes them, pure: their kind, label, meta, buttons, the machine's reason
```

```
    Views/Island/Inbox/         the Inbox tab: InboxIslandView (.inbox: the stories bar and one card at a time) + InboxZeroView (.inboxZero),
                                NotchInboxCard (the card any kind is drawn as, queued or docked in a session; ApprovalCommand,
                                NotchInboxLink), NotchInboxRow (one line, one action: the Chat's rows)
                                InboxDigestStrip (the machine's digest over the card and Home's Up next: Open ↗, ✕ marks it seen)
```
