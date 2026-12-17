# Features/Writing

Write with Luna: controller, service, models, word diff, spell layer, text sources, coach, the polish card and Settings.

## Files

### Island/
- `CoachIslandView.swift`
- `WriteIslandView.swift`

### Live/
- `CardPlacement.swift`
- `Chunker.swift`
- `FactGuard.swift`
- `Fix.swift`
- `PolishSession.swift`
- `Proofread.swift`
- `Rewrite.swift` — Tone
- `SelectionBridge.swift` — AX, direct build
- `SpanLocator.swift` — merge
- `SpellLayer.swift`
- `TextSource.swift`
- `WordDiff.swift`
- `WritingController.swift` — ⌃⌥W end to end; @Observable, in the environment (`.lunaEnvironment()`); `WritingServices` (the Services menu, App Intents) keeps its `.shared` because those entry points have no instance
- `WritingHotkeys.swift`
- `WritingModel.swift` — AppleWritingModel: correct, explain, rewrite, tidy, coach, lesson
- `WritingService+Rewrite.swift`
- `WritingService.swift` — a polish, rewrite
- `WritingServices.swift` — Services menu + App Intents

### Live/Coach/
- `PatternTally.swift`
- `WritingCoach.swift`

### Logic/
- `WritingSettings.swift`

### Settings/
- `WritingPane.swift`

### Views/
- `DiffText.swift`
- `PolishCardView.swift`
- `PolishPanel.swift` — non-activating

## Notes carried from the old map

Each block is the old Map entry that described this area; a name in it may now sit in a neighbouring folder of the same feature.

```
    Models/WritingSettings      Settings → Writing, as one JSON value
```

```
    Services/Writing/           Write with Luna: WritingController (⌃⌥W end to end), WritingService (a polish, rewrite) + WritingModel
                                (AppleWritingModel: correct, explain, rewrite, tidy, coach, lesson), WordDiff, SpanLocator (merge), SpellLayer,
                                TextSource + ClipboardGuard + SelectionBridge (AX, direct build), CardPlacement, FactGuard, Rewrite (Tone),
                                Chunker, WritingHotkeys, WritingServices (Services menu + App Intents); Coach/ (PatternTally, WritingCoach)
```

```
    Views/Writing/              the polish card: PolishPanel (non-activating) + PolishKey, PolishCardView, DiffText
```


## Rules that belong here

Moved from the root CLAUDE.md, which keeps a pointer.

### Write with Luna
- Text is read only on the user's shortcut, a Service or the held key: never polled, never watched while typing. Password fields (`SelectionBridge.isSecure`) and never-read apps are refused before anything, the clipboard included.
- The model never places a fix: it writes the corrected text and `WordDiff` reads the fixes off it; it explains numbered changes it is handed. A correction under 60 % of the words kept is a rewrite and dropped; a rewrite that adds a name, number, day or link (`FactGuard`) is not kept; a tidy of speech that changes the words (`TidyGuard`) is not used.
- Writing goes to Apple's models only (`WritingService.context`, `claudeKey: false`); no model call in the test host. A polish with no model left shows the checker's fixes with one line saying why.
- Replace and Insert happen only from the user's key or click; the card goes first so a paste lands in the app. A selection that changed while the card was open is never written: the result is copied.
- The card's panel, its global mouse monitor and the audio engine exist only while in use. Nothing writing-related runs while idle (`IdleCostTests`).
- The coach keeps counts by rule, never text; one example per rule only with Keep short examples on. CloudKit rules hold for its records (schema V2, lightweight from V1).
