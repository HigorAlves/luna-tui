# Features/Actions

Luna Actions (ask, show, then do): the request model, planner, plan words, the confirmed run with one group undo, the held voice take, and the notch's Ask views.

## Files

### Island/
- `ArrangeThumbnail.swift`
- `AskDoneView.swift` — .askDone: done, refused, failed
- `AskIslandView.swift` — .ask: listening, thinking, asking, preview
- `AskOptionRow.swift`

### Live/
- `RequestModelsLive.swift` — `claudeOnKey(_:)`: whether Claude is on the user's key, which `RequestModels.pick` reads
- `ActionHotkeys.swift` — hold ⌃⌥A; Chat's ⌃⌥O, hold ⌃⌥V
- `ActionRunner.swift` — a confirmed plan + one group undo
- `AskController.swift` — `AskController.live(assistant:speak:footprints:)` builds the app's one and tells `SpeakController` when its take has the mic
- `AskVoice.swift` — the held take
- `ClaudeRequestModel.swift`
- `LiveActionHands.swift`
- `WorldSnapshot+Live.swift`

### Logic/
- `ActionPlan.swift`
- `ArrangeStyles.swift`
- `AskFlow.swift` — phases and keys, a reducer
- `LunaRequest.swift` — what was asked, @Generable
- `PlanWords.swift`
- `RequestModel.swift` — Apple's, a schema naming only what is on screen or parked
- `RequestPlanner.swift` — questions, a plan or a refusal
- `WorldSnapshot.swift` — +Live: owners and frames

### Settings/
- `ActionSettings.swift`

## Notes carried from the old map

Each block is the old Map entry that described this area; a name in it may now sit in a neighbouring folder of the same feature.

```
    Models/ActionSettings       Settings → Assistant → Ask Luna (on, the held key), Open Chat ⌃⌥O and Talk to Chat ⌃⌥V (held), and whose shortcut a key already is
```

```
    Services/Assistant/Actions/ Luna Actions: LunaRequest (what was asked, @Generable), RequestModel (Apple's, a schema naming
                                only what is on screen or parked) + ClaudeRequestModel, WorldSnapshot (+Live: owners and frames), RequestPlanner
                                (questions, a plan or a refusal), ArrangeStyles, PlanWords, ActionPlan, AskFlow (phases and keys, a reducer),
                                AskVoice (the held take), ActionHotkeys (hold ⌃⌥A; Chat's ⌃⌥O, hold ⌃⌥V), ActionRunner (a confirmed plan + one group undo) over LiveActionHands, AskController
```

```
    Views/Island/Ask/           Luna Actions in the notch: AskIslandView (.ask: listening, thinking, asking, preview), AskDoneView (.askDone:
                                done, refused, failed), AskOptionRow, ArrangeThumbnail
```


## Rules that belong here

Moved from the root CLAUDE.md, which keeps a pointer.

### Luna Actions
- Ask, show, then do. Nothing moves before ⏎ or Move them: `AskController.confirm()` is the one caller of `ActionRunner.run` (`AskControllerTests` scans for it). Never approve a Claude Code request, send email, close, quit, delete or type into an app: the planner refuses each and says where to do it.
- One apply path: a run moves a window a main-actor turn through `SnapCoordinator.apply(rect:to:)`, parks through `ParkedShelf`, focuses through `PomodoroEngine` + `FocusDesk`. One group undo; Snapping's ⌃⌥Z is handed to it while it is live (`onUndo`), and any other snap ends it (`onMoved`). The rest is read as the key arrives, never watched (`ActionRunner.canUndo`): ten minutes at most, no window moved by hand, the shelf unchanged under what it parked, the focus it began still the one running (`PomodoroEngine.focusID`). No Fill the rest.
- Actions are not tools. The chat has exactly two, `readWindow` and `lunaStatus`; the window is read only when the message points at it (`Deixis`).
- The model names only what is there: the running apps and the saved desks (`DynamicGenerationSchema`, Claude's `enum`s). Claude understands a request only when the router answers with Claude, and is sent the words plus those names — never a title, a frame or a window's text. Its forced tool call needs `ClaudeService.model` (Opus 5.5, Sonnet 5.5 and Fable 5.1 refuse a forced `tool_choice` with a 400): moving it to one of those means `auto` plus the prompt.
- Owners and frames only (`WorldSnapshot.Window` has no title); `WindowLookupTests` scans every file in `Features/Actions/` (`Live`, `Logic`, `Island`), and `PlanFootprints`, for `kCGWindowName` and `AccessibilityBridge.title(` — a new file there is scanned as it lands. Moving and parking are direct build only; the App Store build plans focus and says "Moving windows needs Luna's direct build."
- No idle cost: the mic only while ⌃⌥A, Talk to Chat's ⌃⌥V or the chat's mic is held, or for a minute at most after a click latches the chat's (`AskVoice.latchedLongest`), footprint panels only while a plan is previewed, keys only through `takeKeys` while Ask shows. No timer, no poll; dots and wave are Core Animation's.
- Luna Actions' replies are text only: no speech out. The one speech out is a session's reply read aloud (Labs `sessionTools`,
  `ReadAloud`, `Speakable`): from its Read aloud or ⌘⇧R, or a reply landing while Luna is in the background with Settings →
  Sessions' Read replies in the background on (off by default); the synthesizer exists only while it reads; never in the test host.
