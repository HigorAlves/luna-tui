# Features/Keys

The window's key registry and routing (KeyRouter, key surfaces) and the key views.

## Files

### Live/
- `KeyDesk.swift` — a surface's keys live: a press, a click and a pick run one path; fire, ask, openPalette, offer, refocus are a screen's
- `KeyRouter.swift` — a window's panes, popups and the one overlay over them: who hears, what is covered
- `KeySource.swift` — what a view gives them

### Logic/
- `BoardKeySurface.swift`
- `InboxMachineKeys.swift`
- `KeyBinding.swift`
- `KeyChord.swift` — g and z, the strip after 400 ms
- `KeyPrompt.swift` — a question with its body and its target: y alone or ↩ too, answered only while the target holds
- `KeyShell.swift` — ? : x; WindowModeKeys: Luna's window's ⌘1–⌘6
- `KeyStroke.swift` — a letter's case is Shift's, never Caps Lock's
- `KeyTable.swift` — what dispatch, help, the footer and the x menu all read; the first surface beats those under it
- `KeyTargets.swift` — what a prompt acts on, with its stamp: seq, gate, run, head
- `MachineKeys.swift` — Harness mode's surfaces, and the log's
- `PaletteCommands.swift` — the `:` commands and what each asks first
- `ProjectKeys.swift`
- `PullKeys.swift`
- `SlackKeys.swift`
- `TicketKeys.swift`

### Views/
- `ActionMenu.swift` — x
- `KeyCapture.swift`
- `KeyConfirm.swift` — the prompts
- `KeyPalette.swift` — :; a session's slash menu is CommandPalette
- `KeyRoot.swift`
- `KeyRowLine.swift`
- `KeySheet.swift` — ?
- `SurfaceKeys.swift`

## Notes carried from the old map

Each block is the old Map entry that described this area; a name in it may now sit in a neighbouring folder of the same feature.

```
    Models/Keys/                the key registry, pure (the window's machine surfaces; PullKeys: Git's): KeyStroke (a letter's case is Shift's,
                                never Caps Lock's) + KeyInput + KeySequence ("h / left", "gg", "1-8", "x P"), KeyBinding + KeySurface (a
                                surface's keys as data) + KeyRow, KeyTable (what dispatch, help, the footer and the x menu all read; the
                                first surface beats those under it), KeyShell (? : x; WindowModeKeys: Luna's window's ⌘1–⌘6), KeyChord (g and z, the strip after 400 ms), KeyPrompt
                                (a question with its body and its target: y alone or ↩ too, answered only while the target holds) +
                                KeyTargets (what a prompt acts on, with its stamp: seq, gate, run, head), PaletteCommands (the `:` commands
                                and what each asks first); MachineKeys (Harness mode's surfaces, and the log's)
```

```
    Models/Keys/InboxMachineKeys the machine's Inbox's keys (InboxKeySurface over TicketGateKeys: A approve all, 1–7 and h/l splits, s, m) and its
                                digest's (DigestKeySurface); the local Inbox keeps InboxKeys
```

```
    Models/Keys/SlackKeys       the machine's Slack tab's keys and its watches' (SlackKeys, WatchKeys); Teams keeps InboxChat's keys
```

```
    Services/Keys/              KeyRouter (a window's panes, popups and the one overlay over them: who hears, what is covered), KeyDesk (a
                                surface's keys live: a press, a click and a pick run one path; fire, ask, openPalette, offer, refocus are a
                                screen's), KeySource (what a view gives them)
```

```
    Views/Keys/                 `keyRoot` (KeyRoot: the window's first responder and where overlays are drawn) and `surfaceKeys` (SurfaceKeys:
                                one surface, `.inline` or `.modal`; in a sheet or popover, its own root), KeySheet (?), ActionMenu (x) + WhichKeyStrip + KeyNotice + KeyFooter,
                                KeyPalette (:; a session's slash menu is CommandPalette), KeyConfirm (the prompts), KeyRowLine. Drawn from
                                PopoverList's and GitActionMenu's parts (PopoverRowView, PopoverHead, ActionRow), never a look of their own
```

```
    Models/Keys/TicketKeys, BoardKeySurface a ticket's keys and the machine board's, in the registry
```

## More from the old map

- `ProjectKeys` — Machine → Projects' keys and a project modal's (1–9 tabs; Import and Reset ask, y alone)
