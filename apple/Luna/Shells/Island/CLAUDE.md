# Shells/Island

Hosts only: the notch window and its parts, root view, header, closed rung, state machine, tab list, IslandState, drafts, mount, layout constants. Each tab's own view lives in its feature's Island/ folder.

## Files

### top level
- `IslandState.swift`
- `IslandServices.swift` — what the window controller and its parts work with (state, timer, focus, snapping, the decks), handed in at init with `= .shared` defaults
- `CompactNowSlot.swift` — the closed island's right ear
- `CompactRung.swift` — the closed rung's order
- `ConnectionStatus.swift`
- `IslandContextChips.swift`
- `IslandDesignBridge.swift`
- `IslandDrafts.swift` — what the user typed, kept across tabs
- `IslandGeometry.swift`
- `IslandHeader.swift` — six tabs left of the camera; "N need you", Drop, Settings right of it
- `IslandHotkey.swift` — the island's shortcut, a Carbon hotkey: no permission needed
- `IslandMount.swift`
- `IslandOutsideClick.swift`
- `IslandRootView.swift`
- `IslandStateMachine.swift`
- `IslandStyle.swift`
- `IslandTab.swift` — the six tabs and their dots
- `IslandTypes.swift`
- `IslandViewContent.swift`
- `IslandWindowController.swift` — the island's window, a facade over the files below; + IslandOutsideClick: a press off the open island closes it, or why not
- `BuddyDrag.swift` — the buddy dragged off the island: the attach drag, its ghost (GhostBotView), the highlight, the drop
- `BuddyPetting.swift` — petting, three slaps to dizzy
- `IslandMonitors.swift` — the Escape and outside-click monitors, the app's notifications, press, drag and release
- `IslandSnapWiring.swift` — snapping's palette, Fill and shelf handed to the island
- `IslandFocusWiring.swift` — the Pomodoro engine and the Focus tab's keys wired to the island
- `IslandDropZone.swift` — the file drop target over the island
- `KeyGate.swift` — takeKeys, releaseKeys, the one key monitor and who holds the keys
- `NoteView.swift`
- `PanelHost.swift` — the panel, its screen and placement, the island's size
- `PointerPoll.swift` — the input loop; `pollInterval(for:pointerStill:)` is the one place that decides its rate
- `SettingsIslandView.swift`
- `StateGlyph.swift`
- `StateViews.swift`
- `TickerView.swift`

## Notes carried from the old map

Each block is the old Map entry that described this area; a name in it may now sit in a neighbouring folder of the same feature.

```
    Views/Island/               IslandRootView, IslandViewContent, IslandWindowController (+ IslandOutsideClick: a press off the open island closes it, or why not), IslandHeader (six tabs left of the camera; "N need
                                you", Drop, Settings right of it), CompactNowSlot (the closed island's right ear), the moments in
                                StateViews, PromptView (the Chat tab: .prompt fresh at 248, .conversation at 320, one mounted view),
                                TodayIslandView (.plan: the Today tab, NotchToday's: Now as a Live Activity, Next up, the strip; opened too by a nudge, Up next or the rung) + CaptureIslandView
                                (⌃⌥Q) + IslandPill
```
