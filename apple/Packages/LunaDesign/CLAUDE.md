# Package LunaDesign

Local package. The design system: tokens (Motion, OKLCH, BuddyTheme, StateInk), the Notch components on the island's black, window chrome and composer selectors, content views (Markdown, Mermaid, syntax) and LoopLayer (loops Core Animation runs).

## Files

### LunaDesign/Content/
- `CodeFence.swift`
- `FindHighlight.swift`
- `MarkdownHooks.swift`
- `MarkdownView.swift` — + TableGrid
- `MermaidFlow.swift` — a ```mermaid flowchart read and laid out by the longest path
- `MermaidView.swift` — + MermaidCache: a flowchart drawn natively, once per fence
- `SyntaxHighlighter.swift`
- `SyntaxText.swift` — Components/
- `WrapLayout.swift`

### LunaDesign/Loops/
- `LoopLayer.swift`

### LunaDesign/Notch/
- `ChecksGlyph.swift`
- `IslandComponents.swift`
- `NotchButton.swift`
- `NotchInk.swift` — the inks
- `NotchMiniTimeline.swift`
- `NotchPills.swift`
- `NotchPopover.swift`
- `NotchQueue.swift`
- `NotchTab.swift`
- `NotchTimeRow.swift` — a time-led row: time, mark, words, one action; Today's and Home's

### LunaDesign/Tokens/
- `BuddyTheme.swift`
- `ColorHex.swift`
- `IslandStyle.swift`
- `Motion.swift`
- `OKLCH.swift` — each buddy's light and dark theme
- `RGB.swift`
- `StateInk.swift`
- `ThemeSource.swift`

### LunaDesign/Window/
- `AgentsChrome.swift`
- `ComposerSelectors.swift`
- `FilterCheckbox.swift`
- `SettingsComponents.swift`
- `WindowChrome.swift`

## Notes carried from the old map

Each block is the old Map entry that described this area; a name in it may now sit in a neighbouring folder of the same feature.

```
    Views/Island/Components/    the window's components on the island's black, for every tab: NotchInk (the inks), NotchTab, NotchButton,
                                NotchStatusPill, NotchClockPill, NotchPriority, NotchTag, NotchPriorityBadge, NotchSummaryLine, NotchQueuePager +
                                NotchStoriesBar + NotchKeycap, NotchMiniTimeline, NotchTimeRow (a time-led row: time, mark, words, one action; Today's and
                                Home's) + NotchRowButton (its small capsule: quiet, theme, calendar blue), onNotchBlack() + NotchPopoverSurface (the window's ComposerChip and
                                PopoverList on black), ChecksGlyph
```

```
    Models/SyntaxHighlighter    a small in-app lexer for code in diffs and code blocks (SyntaxLanguage by path or fence name; tokens per line, a block comment carried; no dependency); SyntaxText (Components/) colours it in one light and dark theme for every diff line and fenced code block, runs cached per line in a bounded cache
```

```
    Components/                 reusable view pieces (FileDropView, LoopLayer — loops Core Animation runs, WrapLayout,
                                MarkdownView (+ TableGrid), MermaidView (+ MermaidCache: a flowchart drawn natively, once per fence),
                                UpdateMenu — "Check for Updates…" and the one factory for a menu item with its SF Symbol)
```
