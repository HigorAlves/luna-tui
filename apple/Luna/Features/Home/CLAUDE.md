# Features/Home

The Home tab: HomeNow, HomeDigest, Up next and the session cards.

## Files

### Island/
- `HomeView.swift`
- `SessionsCard.swift` — several as small Live Activities with Allow inline, one as the hero with its PhaseStepper, none as the day in three numbers; PhaseDots
- `UpNextCard.swift` — on NotchTimeRow, one action a line, the Digest line in the label's place

### Logic/
- `HomeDigest.swift`
- `HomeNow.swift`
- `UpNext.swift`

## Notes carried from the old map

Each block is the old Map entry that described this area; a name in it may now sit in a neighbouring folder of the same feature.

```
    Models/HomeNow              Home's decisions, pure: the hero (phase word, stepper, project, title), the quiet day (shipped, focused,
                                spent), the approved ticket to start
```

```
    Models/HomeDigest           the Digest line on return: what Luna noted while the island was closed 20 min or more (sessions finished,
                                pull requests that moved, messages held), said once
```

```
    Views/Island/Home/          Home, NotchHome's: HomeView, SessionsCard (several as small Live Activities with Allow inline, one as the hero
                                with its PhaseStepper, none as the day in three numbers; PhaseDots), UpNextCard (on NotchTimeRow, one action a
                                line, the Digest line in the label's place)
```
