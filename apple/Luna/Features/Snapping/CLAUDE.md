# Features/Snapping

Window snapping: grid, palette, desks, Fill, rules, the shelf, and the Snapping Settings.

## Files

### Island/
- `DeskThumbnail.swift`
- `ParkedView.swift` — the shelf
- `SnapAccent.swift` — what lights: the buddy's colour
- `SnapFillView.swift` — Fill the rest
- `SnapPaletteGeometry.swift` — drawn = hit-tested
- `SnapPaletteView.swift` — the palette: cards, ⇧ grid, displays, Sizes | Desks

### Live/
- `AXWindowObserver.swift`
- `AccessibilityBridge.swift`
- `AppRulesController.swift`
- `DesktopSpace.swift` — AppKit's y-up to the window server's y-down, in one place
- `FillController.swift` — Fill the rest, LinkedEdgesController
- `FillPlan.swift`
- `FocusDesk.swift`
- `FrameMemory.swift` — restore, undo
- `GlobalHotkeyCenter.swift`
- `LinkedEdges.swift`
- `OwnWindows.swift` — Luna's own windows under its shortcuts
- `ParkedShelf.swift`
- `PlanFootprints.swift` — a Luna Action's footprints
- `SessionTiling.swift` — terminal beside the editor
- `SnapController.swift` — the one apply path
- `SnapCoordinator.swift`
- `SnapFootprint.swift`
- `SnapKeys.swift` — the keyboard palette, a reducer
- `SnapMenu.swift` — menu bar
- `SnapMoves.swift` — cycle, displays, size, portrait
- `SnapService.swift` — settings + the palette model
- `SnapSession.swift` — the drag
- `SnapTarget.swift`
- `WindowLookup.swift` — windows by owner, never title
- `WindowWatch.swift` — what is followed, and its end

### Live/Desks/
- `DeskMatcher.swift`
- `DeskService.swift`

### Logic/
- `AppRule.swift`
- `SnapCommand.swift` — every snapping command + its key
- `SnapLayout.swift` — your layouts, the eight built-in cards, the palette's slots
- `WindowGrid.swift`

### Settings/
- `AppRulesSection.swift`
- `AppTokens.swift` — apps picked by bundle ID: rules, hide while focusing
- `BehaviourTab.swift`
- `DesksTab.swift`
- `LayoutEditor.swift` — the 24 × 12 editor
- `LayoutsTab.swift`
- `PaletteTab.swift`
- `ShortcutsTab.swift`
- `SnappingPane.swift`

## Notes carried from the old map

Each block is the old Map entry that described this area; a name in it may now sit in a neighbouring folder of the same feature.

```
    Views/Settings/Snapping/    Settings → Snapping's five tabs: SnappingPane, PaletteTab, ShortcutsTab, DesksTab, LayoutsTab + LayoutEditor
                                (the 24 × 12 editor), BehaviourTab + AppRulesSection
```

```
    Services/Snapping/          WindowGrid tiling: SnapService (settings + the palette model), SnapSession (the drag), SnapCoordinator +
                                SnapController (the one apply path), SnapMoves (cycle, displays, size, portrait), FrameMemory (restore, undo),
                                SnapTarget, SnapKeys (the keyboard palette, a reducer), SnapFootprint, FillPlan + FillController (Fill the rest,
                                LinkedEdgesController), LinkedEdges, AppRulesController, SessionTiling (terminal beside the editor), ParkedShelf,
                                FocusDesk, SnapMenu (menu bar), GlobalHotkeyCenter, AccessibilityBridge + AXWindowObserver + WindowWatch (what is
                                followed, and its end), DesktopSpace (AppKit's y-up to the window server's y-down, in one place), WindowLookup
                                (windows by owner, never title), PlanFootprints (a Luna Action's footprints), OwnWindows (Luna's own windows under its
                                shortcuts); Desks/ (DeskMatcher, DeskService)
```

```
    Views/Island/Snapping/      SnapPaletteView (the palette: cards, ⇧ grid, displays, Sizes | Desks) on SnapPaletteGeometry (drawn = hit-tested),
                                SnapFillView (Fill the rest), ParkedView (the shelf), DeskThumbnail, SnapAccent (what lights: the buddy's colour)
```


## Rules that belong here

Moved from the root CLAUDE.md, which keeps a pointer.

### Snapping
- Direct build only (`#if !APPSTORE`): sandboxed app can't drive another app via the Accessibility API (`WindowContextCapture` makes the same split). Magnet ships it on the App Store only because its build has no sandbox entitlement — grandfathered; a new submission isn't.
- Hover + release come from global `NSEvent` monitors and the poll loop, never SwiftUI: while another app's window is dragged, that app owns the mouse and the panel is `ignoresMouseEvents`, so `onHover` and gestures never fire.
- Never put an imported Carbon/C opaque pointer (`EventHotKeyRef`, `AXUIElement`, …) in a struct stored in a Dictionary and read with optional chaining: `bindings[id]?.field` returns a **garbage value for a missing key** (reads payload without checking the optional's tag); `if let b = bindings[id]` correctly yields nil. `GlobalHotkeyCenter` keeps Carbon ref and Swift value in two separate dictionaries for this reason — don't merge them. The shelf, rules and links keep each element in a `final class` entry in an array.
- One apply path: `SnapController.apply(frame:to:display:)` / `apply(rect:to:)` moves every window — palette, keys, keyboard palette, desks, Fill, app rules, focus's desk, session tiling. All go via `SnapCoordinator` (last failure, Fill offer) except rules, which call the controller so a rule offers no Fill. Two deliberate exceptions set a frame directly: a linked edge's partner following (`LinkedEdgesController`) and a parked window put back (`ParkedShelf`). Luna's own windows (the board, Settings) are framed as `NSWindow`s (`OwnWindows`): its snapping shortcuts reach them, Accessibility is never asked about Luna's own process (the question would come back to its busy main thread). Never a third.
- Owners and frames only: pid, bundle ID, `kCGWindowOwnerName`. Snapping never reads `kCGWindowName` or `AccessibilityBridge.title(of:)` — desks, Fill, the shelf and rules name a window by its app.
- Nothing runs between the user's moves: AX observers only for linked windows and apps with a rule; the footprint panel exists only while the palette or Fill is open; screens and app quits are heard (`didChangeScreenParameters`, `didTerminateApplication` — restore and undo forget a quit app's windows), never polled; ⇧ is read in the drag's poll tick.
- Palette, Fill and the shelf take keys through `IslandWindowController.takeKeys` (one owner at a time, given back on close) — never a second key monitor. A taker's `lost` gives its keys back (`releaseKeys`), never only forgets them; the panel keeps the keyboard across a tab switch only after the user's own tab click (`IslandTabClick`, `KeyHandback`). Palette drawn and hit-tested from `SnapPaletteGeometry`'s constants, never measured.
- Nothing moves unasked: a desk for connected displays, or the windows from before focus, waits in Up next until pressed; Fill waits for 1–4 or a click; a rule places a new window once, never again. Visual changes follow `island-redesign.html#snapping` (the study draws what shipped).
