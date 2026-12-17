# Package BuddyEngine

Local package. The buddy engine: BotEngine, BuddyController, BuddyShape, FrameDemand, the twelve BuddyDesigns and kit, shared emotes, state cues, ring loops, and the greeting and drop moments (pure drawing, no app state).

## Files

### BuddyEngine/
- `BuddyEnvironment.swift`
- `BuddyTypes.swift`
- `ColorHex.swift`

### BuddyEngine/Animation/
- `BotEngine+Drawing.swift`
- `BotEngine.swift`
- `BotPose.swift`
- `BuddyController.swift`
- `BuddyShape.swift`
- `BuddySkin.swift`
- `Ease.swift`
- `FrameDemand.swift` — how often the picture needs a frame
- `UploadSequenceEngine.swift`

### BuddyEngine/Buddies/
- `BrukBuddy.swift`
- `BuddyDesign.swift`
- `BuddyKit.swift` — painting
- `BuddyThemeBuddies.swift`
- `ChipBuddy.swift`
- `EmberBuddy.swift`
- `HootBuddy.swift`
- `KaiBuddy.swift`
- `LunaBuddy.swift`
- `MemoBuddy.swift`
- `MisoBuddy.swift`
- `PixelBuddy.swift`
- `RingLoop.swift`
- `SharedEmotes.swift`
- `SolBuddy.swift`
- `SproutBuddy.swift`
- `StateCueRenderer.swift`
- `WispBuddy.swift`

### BuddyEngine/Moments/
- `DropMoments.swift`
- `GreetMoments.swift`
- `MomentKit.swift` — pose, player, drawing helpers

## Notes carried from the old map

Each block is the old Map entry that described this area; a name in it may now sit in a neighbouring folder of the same feature.

```
    Services/Animation/         BuddyController, BotEngine, FrameDemand (how often the picture needs a frame), BuddyShape, UploadSequenceEngine
```

```
    Services/Buddies/           the twelve BuddyDesigns, BuddyKit (painting), SharedEmotes, StateCueRenderer, BuddyIcons,
                                BuddyTheme + OKLCH (each buddy's light and dark theme)
```

```
    Services/Moments/           MomentKit (pose, player, drawing helpers), GreetMoments, DropMoments — each buddy's greeting and file drop
```
