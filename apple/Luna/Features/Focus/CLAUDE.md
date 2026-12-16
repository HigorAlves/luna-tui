# Features/Focus

The Pomodoro focus: engine, history, session, gate, recap, the Focus tab, the timer's bubble and Settings.

## Files

### Island/
- `CountdownRing.swift`
- `FocusBeforeCard.swift` — + FocusSwitch
- `FocusBubbleView.swift` — the timer's bubble beside the closed island; FocusHeaderTab, FocusHeaderNote
- `FocusChartView.swift` — FocusWeekCard
- `FocusRecapCard.swift` — + BreakIdeaCard
- `FocusRunningCard.swift` — + BesideYouRow, FocusHeldCard, FocusBreakCard
- `PomodoroView.swift` — FocusCard, FocusPips

### Live/
- `FocusHistory.swift` — a record per session, in LunaStore
- `FocusSession.swift` — one focus: its ticket, the agent paired beside it, what it held, the recap; follows the engine and the queue by observation
- `FocusStore.swift` — history by day
- `PomodoroEngine.swift` — the focus timer: `startFocus`, the one way a focus begins; Done early, "+10 m", how a focus ended, its spans with a pause a gap

### Logic/
- `FocusBlocks.swift` — Plan my day's focus blocks, kept in `Board.focusBlocks`; what the timelines draw in focus red
- `FocusConflict.swift`
- `FocusGate.swift` — quiet focus and what gets through, pure
- `FocusKeys.swift` — + FocusScreen: which card, ↩ and space
- `FocusPick.swift` — today's approved tickets, the pairs; FocusWords
- `FocusRecap.swift` — + FocusHeld, FocusPairOutcome, BreakIdea
- `FocusRules.swift`
- `FocusWeek.swift` — the week by project against the goal
- `Pomodoro.swift`

### Settings/
- `FocusDeskSection.swift` — Settings → Focus's desk
- `FocusRulesSection.swift` — Settings → Focus's quiet focus and what it lets through

## Notes carried from the old map

Each block is the old Map entry that described this area; a name in it may now sit in a neighbouring folder of the same feature.

```
    Models/FocusRules           Settings → Focus's one list: quiet focus, and what gets through it (P0 messages, VIPs, an agent blocked, meetings)
```

```
    Services/Pomodoro/          PomodoroEngine (the focus timer: `startFocus`, the one way a focus begins; Done early, "+10 m", how a
                                focus ended, its spans with a pause a gap), FocusHistory (a record per session, in
                                LunaStore), FocusStore (history by day), FocusSession (one focus: its ticket, the agent paired beside it, what it
                                held, the recap; follows the engine and the queue by observation), FocusGate (quiet focus and what gets through,
                                pure), FocusPick (today's approved tickets, the pairs; FocusWords), FocusRecap (+ FocusHeld, FocusPairOutcome,
                                BreakIdea), FocusWeek (the week by project against the goal), FocusKeys (+ FocusScreen: which card, ↩ and space),
                                FocusBlocks (Plan my day's focus blocks, kept in `Board.focusBlocks`; what the timelines draw in focus red)
```

```
    Views/Island/Pomodoro/      the Focus tab: PomodoroView (FocusCard, FocusPips), FocusBeforeCard (+ FocusSwitch), FocusRunningCard (+ BesideYouRow,
                                FocusHeldCard, FocusBreakCard), FocusRecapCard (+ BreakIdeaCard), FocusChartView (FocusWeekCard), the ring,
                                FocusBubbleView (the timer's bubble beside the closed island; FocusHeaderTab, FocusHeaderNote)
```
