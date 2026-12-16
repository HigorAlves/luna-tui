# Features/Scenes

The desktop scenes: world, runtime, director, library, props, triggers, overlay and card views.

## Files

### Live/
- `SceneDirector.swift` — takes its `IslandState` and `SceneOverlayController` in init; hands itself to the overlay
- `SceneEvents.swift`
- `SceneLibrary.swift`
- `SceneOverlayController.swift`
- `SceneProps.swift`
- `SceneRuntime.swift` — clock, stages, actor
- `SceneTriggers.swift` — when and where
- `SceneWorld.swift` — the desktop

### Views/
- `SceneCardView.swift` — the message card
- `SceneOverlayView.swift` — one screen's share of a scene

## Notes carried from the old map

Each block is the old Map entry that described this area; a name in it may now sit in a neighbouring folder of the same feature.

```
    Services/Scenes/            SceneWorld (the desktop), SceneRuntime (clock, stages, actor), SceneDirector, SceneLibrary,
                                SceneEvents, SceneProps, SceneTriggers (when and where), SceneOverlayController, IslandGeometry
```

```
    Views/Scenes/               SceneOverlayView (one screen's share of a scene), SceneCardView (the message card)
```


## Rules that belong here

Moved from the root CLAUDE.md, which keeps a pointer.

### Scenes
- Async scripts awaiting `SceneClock.frame()` (via `SceneActor.step()`, which holds while the buddy is carried). Never sleep or use timers in a script.
- Director ticks at display rate only while a scene plays. Idle: nothing scene-related runs except the random scene's one-shot timer.
- Read window frames and owner names only — never window titles or contents.
- Never come out during focus, over an approval or question, or while the screen is shared. Over a full-screen app or while typing → play in the island (`SceneTriggers.liveGuards`).
- Event messages go through `SceneTriggers.event`; fall back to the island's own way when Bring messages is off. While a scene's buddy is out, `IslandState.buddyIsOut` hides the island's own.
- Draw only on touched screens: director sums the buddy's reach, the card and each prop's `bounds` every frame (`touched`); others pause. New `SceneProp` must declare its ink reach in `bounds` (nil wakes every screen) and be added to `propNames` in `ScenePropRenderingTests`, which checks every inked pixel against it.
