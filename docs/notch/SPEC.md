# Luna — specification

Units: macOS points. Code is the reference for every value; a section names the design study when one sets it.

---

## 1. Window and notch

- Borderless `NSPanel`: `styleMask [.borderless, .nonactivatingPanel]`, transparent background, no shadow. Level above the menu bar and full-screen apps (`.mainMenu + 3` or equivalent). `collectionBehavior [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]`.
- Fixed 720 × 344 (tallest view 320 + room for the open spring's overshoot), anchored top-centre on the notched screen. Island drawn inside, flush with the top edge.
- **Click-through** — transparent area must never swallow clicks. Toggle `ignoresMouseEvents` on whether `NSEvent.mouseLocation` is inside the island shape + 6 pt margin. Rate:
  - 60 Hz while the island is on screen;
  - 10 Hz while hidden (only hover-wake matters);
  - 10 Hz while closed with the pointer at rest for 2 s — back to 60 Hz on the first tick that sees the pointer move or a button go down.
- Panel becomes key only while an island text field has focus (prompt, mail). Otherwise never steals focus.
- Notch detection: `NSScreen.safeAreaInsets.top` > 0 plus `auxiliaryTopLeftArea` / `auxiliaryTopRightArea`. Width `wN` = screen width − both auxiliary areas; height `hN` = `safeAreaInsets.top`. Prototype uses `wN = 184`, `hN = 32`; app uses real values.
- No notched screen (lid closed): fake black notch 184 × 24, top-centre on the main screen.
- Mouse tracking: poll `NSEvent.mouseLocation` every frame while visible, 10× a second while hidden. No permission needed.

### Island shape
- Black `#000` rectangle. Square top corners (blends into screen edge); bottom radius 14 pt in hidden/peek/compact, 30 pt in expanded.
- Two concave 14 pt "ears" outside the top corners, flowing into the screen edge (prototype: `#island::before/::after`).

## 2. Island modes

Look set by `docs/design/island/island-redesign.html`; this section and §5 describe it as built.

| Mode | Width | Height | Buddy | Right ear |
|---|---|---|---|---|
| `hidden` | wN | hN | invisible | nothing |
| `peek` | wN + 64 | hN | Ø 18, centre x = 19 | nothing |
| `compact` | wN + 160 | hN | Ø 20, centre x = 40 | one rung (below) |
| `expanded` | 640 | 160, 176, 248 or 320 (§5) | the rail: Ø 48 at (56, 96) | — |

Ø = body diameter. Buddy canvas side = Ø / 0.6: body takes 60 %, rest is particles, hands, badge.

**Closed island says one thing at a time.** Buddy (ring + pip) shows *how*; right ear says *what*. `CompactRung` picks the first that applies:

1. **Needs you** — approval ("Allow", amber) or question ("Answer", cyan); count when several wait.
2. **Stopped** — session error ("Error"), or plan limit (shows reset time).
3. **Focus** — running timer chip: 14 pt ring, time left, session pips.
4. **Meeting** — event starting within 10 minutes ("8 min") or on now ("Now"), in its calendar's colour.
5. **Working** — spinner + turn's live time; count when several sessions work.
6. **Done** — session finished while closed; stays until the island opens.
7. **Near the limit** — 5-hour window 80 % used: small meter + percentage.
8. **Parked** — windows parked in the notch (§5c): the Dock's put-away glyph + how many; a click opens the shelf.
9. **At rest** — nothing by default; Settings → Island can show the next event's time or plan usage.

## 3. Behaviour rules

1. **Buddy lives in the notch.** While someone is there, island ≥ `compact`, sessions or not.
2. **Mouse over notch** while `hidden` → `peek` at once; buddy pops out waving (hands + `peek` + `greet` sounds). Mouse stays 650 ms → `expanded` (Home). Leaves during peek → `hidden` after 600 ms.
3. `compact`: buddy's eyes follow the mouse anywhere on screen.
4. **Hover in compact** → `expanded` after 200 ms. Click buddy in compact → `expanded` at once.
5. **Auto-close** after **15 s without activity** (mouse movement over the island, click, keystroke). Configurable: 10, 15, 30 s or Off in Quick settings; any value in Settings · "Close the island after"; 0 = Off. Leaving the island does not close it. Last 10 s: 2 pt line at bottom centre (160 pt → 0, white 35 %) shows the countdown. `Esc` closes.
6. **User away** — no pointer over the island and no session event for 3 min (Settings · "Hide the buddy after") → `hidden`. Never while a session works or an approval/question waits: closed island is then the only sign. First movement or next session event → `compact`.
7. **Alerts** (permission, question, error): island opens by itself on the alert view, **even if user is away**; no auto-close until answered. Approving takes a click; no key does it.
8. **Finished**: focused session opens the `finished` view; any other session finishing leaves the *Done* rung for the next open.
9. Several alerts: queued, one at a time, arrival order.
10. **Focus**: buddy represents the focused session — latest alert, else the user's pick, else the busiest.

## 4. Island animations

- Open / grow: 520 ms spring, slight overshoot, ≈ `cubic-bezier(.32,1.22,.42,1)`: `Motion.open`, `.spring(duration: 0.5, bounce: 0.28)`.
- Close / shrink: ~350 ms, no overshoot: `Motion.close`, `.spring(duration: 0.35, bounce: 0)`. Spring, not the prototype's `cubic-bezier(.45,0,.2,1)`, so a close reversed half-way keeps its velocity.
- Shell, buddy, content: one transaction, by mode or by view. Content laid out at final size, revealed by the shape. Every curve is a `Motion` token; under Reduce Motion each is a short ease, no bounce.
- Width, height, radius animate together. Buddy stays on the rail between tabs; only self-drawing views (greeting, drop, scenes) place it elsewhere.
- View content: exit 160 ms (opacity 0, scale 0.97); enter after 160 ms delay (container already growing).
- Entering `expanded` → buddy blinks.
- Sounds: `open` on open, `close` on close.

## 5. Views (expanded mode, width 640)

**Frame**, same on every tab:

- **Header**, 34 pt: tabs **Home · Sessions · Calendar · GitHub · Focus · Chat** left; **Drop**, **Settings** right (actions, not places). Current tab shows name + icon in buddy's theme. Dot on another tab:
  - amber = waits on you (approval/question → Sessions; meeting within 10 minutes → Calendar);
  - white = news (reviews waiting → GitHub).
  - Session view lights Sessions; integration card lights Home; moments light none.
- **Rail**: buddy Ø 48 at (56, 96), every tab. Content starts x = 106 (`IslandConst.contentLeading`).
- **Heights**: **160** glance, **248** read. One session 320; drop keeps the upload canvas's 176.
- **Cards**: radius 18, background `#14161A`, border white 3.5 %. Section labels 8.5 pt bold caps, 0.6 tracking, white 34 %, name their count. Rows 25 pt. Tabular digits. Overflowing list says how many more.
- **Colours**: state colours (`BotState.hex`) same for every buddy. Meters one scale (`IslandStyle.meterHex`): green under 60 %, then amber, red from 85 %. Buddy's theme colours its voice lines, current tab, switches, sliders, chat name tag, single-series charts — never a state.

Moment card wash: radial gradient from bottom (centre 50 % / 130 %, radius 280) in state colour — red `rgba(251,117,112,.55)`, green `rgba(20,195,124,.5)`, pink `rgba(238,116,179,.55)`, amber `rgba(214,151,21,.42)`, cyan `rgba(21,185,204,.38)`.

| View | Height | Content |
|---|---|---|
| `overview` (Home) | 160 | **Now and next.** Sessions card (294 wide): none → buddy's line in its theme + last session to finish; one → title + task ticker; several → up to three rows, waiting-on-you first and tinted, "+N more in Sessions" past three. Up next card: three most pressing other things (`UpNext`) — today's next event, failing checks, reviews, 5-hour limit, focus, news from followed integrations. Each line opens its tab or card. |
| `empty` | 160 | Home, nothing running. |
| `claude` (Sessions) | 248 | Six session rows (waiting first), each with context ring + turn time; plan limits with reset; spend today and over 14 days, one bar a day in buddy's colour. |
| `session` | 320 | One session: state chip in state colour, model, mode, context, cost, pull request; transcript with this turn's tool calls as quiet lines; current activity + turn time; composer. |
| `calendar` | 160 | Next timed event + countdown (amber within 10 min), progress line while it runs; today as a 9–18 strip with a now line; then next two events or tomorrow's first. Rows open Calendar. Loading, permission, restricted states say so. |
| `plan` | 248 | Today's plan, not a tab: opened by the buddy's nudge, Up next or the timebox rung. The board's Today column and the day's events, now first, one action each (Done, Focus, Join); the buddy's line with its buttons; Capture and Open the board at the foot. |
| `capture` | 160 | Quick capture (⌃⌥Q): one line into Intake, its tokens (`#label @project =45m !high`, a day or time in words) shown as chips before ⏎. |
| `github` | 248 | Buddy's latest GitHub word in its theme (cleared once seen); two columns — waiting on you; yours with one tag each (failing, merge, running, changes, draft, conflicts) — three rows each + link to the rest. Not connected → setup. |
| `pomodoro` (Focus) | 160 | §5b. |
| `prompt` (Chat) | 248 | Removable context chip, the engine's badge, New chat, transcript with buddy's name over replies, typing dots while waiting, errors in place (Ask Claude when a key exists), field. Nothing can answer → one row with the reason and its action. |
| `upload` (Drop) | 176 | Dashed zone beside the buddy naming where a file can go (`DropChoice`); Choose… picks one without dragging. |
| `uploading` | 176 | Upload canvas: buddy rides the progress bar. |
| `choose` | 176 | "file is ready." + `DropChoice` list: Send to <session> first when one runs, then Ask <buddy> about it, then Email it. |
| `mail` | 248 | To, Subject, message, Send, Cancel. |
| `integration` | 160 | One integration's card: mark + name, a way out, three rows opening their items (`IntegrationFeed`). |
| `settings` (Quick settings) | 160 | Sound + volume, auto-close 10/15/30 s or Off, the buddy, each connection's status (opens its fix). |
| `approval` | 160 | Who asks, tool, queue position; command on one line, expands on click; Deny, Allow, Always allow. |
| `question` | 160 | Who asks, question header + position (1 of 3), options, typed answer, Answer in terminal. |
| `error` | 160 | Who stopped, after how long; failed step; Open terminal (the session's own), OK. |
| `finished` | 160 | Who finished, how long (or what Claude said); Reply, Open terminal, OK. |
| `confused` | 160 | "Too many slaps at once." |
| `note` | 160 | Short message (mail sent…), closes itself. |
| `snapping` | 248 | The window palette (§5c): its own header in the tabs' row; eight cards of zones or the ⇧ grid; display chips; from ⌃⌥S, Sizes \| Desks and a key hint line. |
| `snapFill` | 160 | Fill the rest (§5c): what was snapped and the gap left; up to four windows by app, clicked, or keyed 1–4 after ⌃⌥S. |
| `parked` | 160 | Windows parked in the notch (§5c), a chip each, keyed 1–9; ⏎ puts back the first. |
| `ask` | 248 | Luna Actions while they work (§10d): listening, thinking, Luna's question as up to four numbered choices, the plan a line a window with Move them. |
| `askDone` | 160 | Luna Actions' last word (§10d): the buddy's line with Undo ⌃⌥Z and Save as desk, a refusal and where to do it, or why it couldn't. |

### Task ticker (Home, one session)
- 44 pt window, top/bottom gradient mask: previous step dim with a check; current one shimmering (grey → white → grey gradient).
- New step: current row slides up and dims as the new one comes in.
- Rows = session's latest actions (tool + target: "Edit Invoice.swift", "Bash npm test").

### Buttons
- Pill, 12.5 pt medium, background white 9 % (hover 15 %). Primary: background `#F3F7FC`, text `#090B0F`. Press: scale 0.94.

### 5b. Pomodoro (`pomodoro`)

Focus timer, built to the island's conventions.

| Mode | Shows |
|---|---|
| `hidden` | nothing. Closed island stays closed, even with a session running |
| `compact` | focus rung: 14 pt ring, remaining time, session pips |
| `expanded` | left card: 80 pt ring, labelled main button (Start focus, Pause, Resume, Start break), Stop, Skip, Stopwatch, session chain in words, warning when a meeting starts before the session ends; right card: 7-day chart, always focus red |

Hairline countdown on the notch edge while hidden: built, then cut — a running timer is no reason to keep something on screen.

- **Phases**: `focus` (25 min, red `#FB7570`), `shortBreak` (5 min, green `#14C37C`), `longBreak` (15 min, blue `#38BDF8`), `stopwatch` (open-ended, violet `#B888FA`). Durations and cycle length configurable in Settings.
- **Chaining** counts completed *focus* sessions, not phases: long break after every Nth focus. Stopwatch never chains.
- **Deadline-based.** `PomodoroEngine` stores `endsAt`, derives remaining time — survives sleep, wake, dropped ticks. 1 Hz tick only drives redraw + deadline detection.
- **Only focused time recorded.** Breaks never reach `FocusStore` (streak and chart stay honest). Early stop banks time actually focused; nothing elapsed → nothing recorded.
- **History syncs.** One record per focus session in `LunaStore`, through the user's iCloud private database when the build carries the entitlement and Settings → General → iCloud is on; chart and streak sum every device's sessions per day.
- **Skip** ends the phase now. Skipped focus not counted as completed, minutes worked kept; next break is the one a finished focus would have earned.
- **Streak** = consecutive days with focused work, anchored on today if today has work, else yesterday — must survive the morning before the first session.

### 5c. Window snapping (`snapping`)

Drag a window to the notch → the palette opens in the island; release over a zone to tile. ⌃⌥S opens the same palette from the keyboard; every size also has its own shortcut (how Magnet users drive it). Beyond one window: desks, Fill the rest, linked edges, app rules, parking, a desk for focus, a session's terminal beside the editor. Study: `docs/design/island/island-redesign.html#snapping`.

- **Direct build only.** Moving or watching other apps' windows needs the Accessibility API; the sandboxed App Store build can't. All of it `#if !APPSTORE`, like `WindowContextCapture`; the App Store build's Settings → Snapping says "not available", nothing else changes.
- **Before the permission.** Every way in — a window carried to the notch, ⌃⌥S, any snapping key, a desk, Park — checks Accessibility at the press (`SnapCoordinator.permitted`). Not granted: nothing moves, and the snapping view opens on a notice instead of the cards ("Allow Luna to move windows" · "Snapping needs the Accessibility permission", where to turn it on, Open System Settings, Not now). It holds the island; ⏎ asks macOS (its prompt lists Luna) and opens Privacy & Security → Accessibility, esc closes. Over a drag it shows at once and takes the keys once the window is let go. App rules and the session's editor tiling stay quiet: they act on their own, not on a press.
- **Grid 24 × 12** (Magnet's): halves, thirds, quarters, sixths. Row 0 = top, matching the Accessibility API's y-down frames — no coordinate flip anywhere in the feature.
- **Off.** "Enable window snapping" off holds everything snapping runs or offers: no key bound, app rules and linked edges let go (their observers with them), an open Fill closes, and Up next's desk offers, the menu bar's Desks ▸, Park Window and Parked Windows ▸, the focus desk and the terminal beside the editor wait. On again, they come back; a desk offer still within its ten minutes shows again.
- **Privacy.** Windows are known by owner (pid, bundle ID, `kCGWindowOwnerName`) and frame only — never a title or contents (`kCGWindowName` is never read). AX observers exist only for linked windows and apps with a rule; the footprint panel only while the palette or Fill the rest is open. Desks are saved in `LunaStore` (synced to the user's iCloud when sync is on); the parked shelf and the windows held for focus live in memory.

**The palette** (`.snapping`, read height 248; drawn and hit-tested from `SnapPaletteGeometry`'s constants, never measured)
- **Eight cards**, two rows of four from x = 106, 125 × 78, 8 apart across and 10 down: Halves · Top & Bottom · Quarters · Thirds · Two Thirds Left · Two Thirds Right · Center & Sidebars · Screen. Together they hold all 18 sizes the shortcuts have. Center sits inside Maximize on the Screen card: drawn lighter, on top, hit first. Settings puts any built-in card or a layout of the user's own in each of the eight slots.
- **Header** names the zone under the pointer and the size it lands at in points, on the display it lands on ("Left Two Thirds" · "1008 × 944 · Built-in Retina Display"); nothing under it: "Drop to tile" · "Point at a zone · <display>".
- **Footprint**: a click-through panel at `.floating` draws the target rect on the real screen in the buddy's island colour (`BuddyTheme.island`, read each time it appears), with a 1 pt rim outside its line in the same hue darkened for a light window (the theme's light accent: the island colour alone holds only 1.8–2.9:1 on white, the rim ≥ 3:1); Core Animation fade; made on first use, let go once faded. Off in Settings → Behaviour.
- **Colour**: everything snapping lights — the hovered zone, the grid's sweep, the focused card, the display rested on, the lit ⇧ Grid pill (its text the theme's on-accent), Fill's check and hovered chip, the rail's park ring, the permission notice's tile, the footprint — is the buddy's island colour, decided once in `SnapAccent`; each keeps its own opacity of it. A desk thumbnail's eight app hues are categorical and stay the same for every buddy.
- **⇧ during a drag** (read from `NSEvent.modifierFlags` in the poll tick, no new monitor) swaps the cards for a 12 × 6 grid over the same area; each cell is 2 × 2 grid units. The cell under the pointer when ⇧ is first seen is the anchor; moving sweeps. Header: "Your size" · "10 of 24 columns · 6 of 12 rows · 630 × 472".
- **Other displays**: with more than one, their names sit in the header right to left from the ⇧ Grid pill (≤ 96 pt each, ≤ 288 in all). The lit chip is where zones land; resting on another 0.4 s washes it in the buddy's colour, then makes it the target.
- **Park**: holding the window over the buddy rings the rail; release parks it (below).
- **Keyboard palette (⌃⌥S)**: captures the window in front, opens `.snapping` and takes the island's keys (`IslandWindowController.takeKeys`). `SnapKeys` is a pure reducer. Sizes side: ← → walk zones, ↑ ↓ ±4 cards, 1–8 jump to a card, G grid (arrows move, ⇧ arrows sweep), ⏎ snap, P park, ⇥ Desks side, esc close. Desks side: ↑ ↓, ⏎ or 1–9 put a desk back, ⌘S save one. A hint line at the foot names the side's keys.

**Keys** — every default `⌃⌥` + one key, Magnet's binding where it has one, so muscle memory transfers; the display moves add `⌘`, since `⌃⌥` and the arrows are the halves. Settings → Snapping → Shortcuts, by group:

| Group | Command | Default |
|---|---|---|
| Half Screen | Left · Right · Top · Bottom Half | `⌃⌥←` `⌃⌥→` `⌃⌥↑` `⌃⌥↓` |
| Quarters | Top Left · Top Right · Bottom Left · Bottom Right | `⌃⌥U` `⌃⌥I` `⌃⌥J` `⌃⌥K` |
| Thirds | Left · Center · Right Third | `⌃⌥D` `⌃⌥F` `⌃⌥G` |
| Two Thirds | Left · Right Two Thirds | `⌃⌥E` `⌃⌥T` |
| Center & Sidebars | Left Sidebar · Wide Center · Right Sidebar | `⌃⌥B` `⌃⌥N` `⌃⌥M` |
| Screen | Maximize · Center · Restore | `⌃⌥↩` `⌃⌥C` `⌃⌥⌫` |
| Move & Size | Previous · Next Display | `⌃⌥⌘←` `⌃⌥⌘→` |
| Move & Size | Larger · Smaller · Undo | `⌃⌥=` `⌃⌥-` `⌃⌥Z` |
| Palette | Open Palette · Park Window | `⌃⌥S` · none until set |
| Desks | Desk 1–9 | `⌃⌥1`…`⌃⌥9` |

- **Center & Sidebars** are Luna's own, full height: Wide Center = middle 7/12 (cols 5–18); Left / Right Sidebar = 5/24 at each edge. Center = 16 × 8 in the middle.
- **Pressing again** (Settings → Behaviour): Cycle sizes (default) — ⌃⌥← on a left half goes ⅔, then ⅓, then ½, only while the window still sits on the previous step (±2 pt); or Next display — same size, on the display that way.
- **Display moves** keep the window's share of the usable area; displays ordered by minX, then minY (`DisplayOrder`); a no-op with one display. **Larger / Smaller** move each edge 1/24 of the width and 1/12 of the height around the centre, clamped, never under 25 % or the window's own minimum. **Undo** walks back a window's own moves (20 deep); **Restore** = its size before the first snap of a run, not one step. Both are memory only, forgotten when a linked window closes or the window's app quits (`didTerminateApplication`, heard, never polled).
- **Portrait thirds** (on by default): on a portrait display the thirds and two thirds run top to bottom.
- Custom layouts (Settings → Layouts) get a key that cycles the window through their zones.
- Registered via Carbon `RegisterEventHotKey`, which consumes the keystroke. `NSEvent.addGlobalMonitorForEvents` can't — `⌃⌥←` would also reach the focused editor and move its insertion point. A saved binding on a retired default moves to the new one; a new default already used arrives unbound.

**Moving**
- **One apply path**: `SnapController.apply(frame:to:display:)` / `apply(rect:to:)`. Palette drops, keys, the keyboard palette, desks, Fill, app rules, focus's desk and session tiling all move windows through it; every move pushes undo and remembers the original frame. All but app rules go via `SnapCoordinator`, which keeps the last failure and offers Fill after a grid frame lands; a rule calls the controller itself, so it offers none. Two deliberate exceptions move a window directly: a linked edge's partner following (`LinkedEdgesController`), and a parked window put back where it was (`ParkedShelf`). Luna's own Agents window is framed as an `NSWindow`.
- The matched window moves (by window number or frame, within 2 pt), not whichever is focused — two windows of one app stay apart.
- **Drag recognised only when a window actually moves.** Pointer alone would open the palette whenever it crossed the notch.
- Window tiles onto the screen holding its centre, unless a display chip chose another.

**Fill the rest** (`.snapFill`, glance) — after a palette or key snap that leaves room (`FillPlan.gaps`: a half leaves the other half, a center third both thirds, a quarter the other three; maximize and center nothing), the island offers other windows of regular apps on that display: front to back, at most 4, by app icon and name ("Safari 2" for a second window). It takes the keys only after the keyboard palette (⌃⌥S → snap): then bare 1–4 choose, ← → and ⏎ pick, esc closes, and any other key — or any key with ⌘, ⌃, ⌥ or ⇧ — closes it without choosing. After a shortcut snap (⌃⌥←, a layout's key) or a drop, the next keystroke is for the user's app: Fill is clicked only, its chips carry no digits, and the header names the click. "✓ Left Two Thirds" · "Fill the right third · 504 × 944" (keyed) or "Click a window to fill the right third · 504 × 944". Choosing fills the gap and moves to the next; the footprint shows the gap under the hovered chip; esc or 6 s untouched closes. Desks and rules never offer it, and nothing is offered while an approval or question waits or while the island shows a view opened for something else (the chat, Writing, Home): only closed, or on the palette, an offer or the shelf (`FillController.mayOffer`).

**Linked edges** — two windows that end up sharing an edge through Fill, or two snaps within 30 s, are linked: one `AXWindowObserver` per pid for exactly those windows — moves and resizes on the app's element, and each linked window's own `kAXUIElementDestroyedNotification` (a window says it closed; its app does not), dropped when it leaves its last link. With a gap set, the shared edge is two edges the gap apart (± 2 pt). Dragging the shared edge on one moves the partner's to match, the gap kept (≥ 25 % of the pair); moving the opposite edge or the window unlinks; so do closing it and quitting its app.

**Desks** — every window on every display saved under a name and a key, put back with ⌃⌥1–9, the palette's Desks side, or the menu bar's "Desks ▸" ("Save Current Windows as Desk…" too). ⌃⌥N is bound only while a desk holds key N — bound again as desks are saved, rekeyed, deleted or arrive from iCloud — so an empty one stays the app's.
- **Saved** (`DeskRecord` + `DeskWindowRecord`, schema V3): per window its bundle ID, app name, order within its app, display index and frame as shares of the usable area; the displays' shape (`DisplayShape.signature`, e.g. `1512x982@0,0|2560x1440@1512,-458`).
- **Put back** (`DeskMatcher`): the n-th saved window of an app takes the app's n-th window open now, front to back; extra saved windows are skipped. The windows held before focus also carry each window's number, in memory only (never in a record), and go to that window first, then by order among the rest; on other displays, mapped by display index, clamped. "Open apps that aren't running" (off by default) waits up to 5 s for each one's first window.
- **Offered, never applied**: with "Offer when these displays connect" on, a display connecting that makes the desk's shape (within 30 s, as macOS settles where it goes) puts "Studio Display connected · Put your Coding desk back?" in Home's Up next (score 50, below reviews) for 10 minutes, once; × dismisses. A resolution or arrangement changed, or a display unplugged, is no display connecting: nothing is offered. Nothing moves until pressed. The windows before focus stay offered through any display change.
- **Thumbnails**: each display in small, its windows as tiles in their app's colour — one of eight hues by a stable hash of the bundle ID; within a desk no two apps share one (a colliding app takes the next free hue, in the desk's order).

**App rules** (Settings → Behaviour) — per app: a size from the palette's zones, which display (the window's own or a named one), and when (every new window, or the first since launch). Only ruled apps are followed (workspace launch/quit, plus one `kAXWindowCreatedNotification` observer per running ruled app; one macOS refuses, as it often does an app still launching, is asked for again after 0.25, 0.5, 1 and 2 s, then left until the rules are next followed or the app launches again). A new ordinary window (`AXStandardWindow`: never a sheet, panel or dialog) is placed once its frame reads the same twice 150 ms apart with no mouse button down (≤ 1.5 s), once, and never moved again; one still under a held button after that — a tab torn off — is left where the user puts it. A window a desk just put back is the desk's: no rule moves it, settling or later.

**Park in the notch** — rail drop, ⌃⌥S then P, Park Window's key once set, or the menu bar: the window is minimized and kept on a shelf in memory (its frame, app, time; the AX element in a `final class` entry in an array). The closed island's rung `.parked(count)` comes after Near the limit, before At rest; a click opens `.parked` (glance): a chip per window ("Safari" · "parked 10:12"), a click or 1–9 puts one back (un-minimize, raise, its old frame — or, with its display gone since, the same share of the display it is on now, else the main one: never off-screen), ⏎ the first. The rung ranks low, so the menu bar has a way back too: "Parked Windows ▸", shown only while a window is parked, lists each by app and time ("Safari · parked 10:12", its app's icon), puts the one chosen back, and "Put All Back" every one. An app that quits takes its entries; a window taken back from the Dock by hand stops counting when an app next comes forward (`didActivateApplication`, heard only while something is parked).

**Focus puts a desk out** (Settings → Focus → While focusing) — when a focus phase begins (start or chain, not resume), the windows are held in memory (first focus of a run), the chosen desk is put out and the chosen apps hidden; a break shows them, the next focus hides them again. Stop or reset shows them and Up next offers "Put your windows back? · As they were before focus". Nothing moves until pressed.

**Session beside the editor** (Settings → Behaviour → Open terminal puts it beside: Off by default, or Xcode, Cursor, VS Code, Zed, IntelliJ IDEA, WebStorm, Nova) — Open terminal on a session, with that editor running: once the terminal is active (≤ 1 s), the editor's front window goes to the left two thirds and the terminal's to the right third of the editor's display; a session Luna runs puts the Agents window there. Editor not running → opens as before.

**Settings → Snapping**, five tabs: **Palette** (the eight slots, each a built-in card or a layout, Reset to default) · **Shortcuts** (every command by group; a desk key names its desk) · **Desks** (rename, key, put back, delete, open missing apps, offer on connect; Save Current Windows as a Desk) · **Layouts** (draw zones on the 24 × 12 grid, name, key, the slot it takes) · **Behaviour** (Accessibility permission, the macOS-tiling warning, enable, gap, pressing again, footprint, portrait thirds, app rules, the session editor).

## 6. Project colours

Session colour = project name hashed (FNV-1a, case and surrounding spaces ignored) into ten colours: `#EC4899`, `#FF5A4E`, `#2EC4A0`, `#F29B38`, `#7C5CFF`, `#38BDF8`, `#14C37C`, `#EAB308`, `#60A5FA`, `#E879F9`. Same name → same colour every launch.

Claude Code session name = working directory name (`cwd`), via a configurable alias table (e.g. `sbe-hub` → "SBE Hub").

## 7. The buddy

Prototype's `Bot` class ported **as is** to Swift (`Canvas` inside `TimelineView(.animation(paused:))`). Original body constants (prototype's default track):

- R = 0.3 × canvas side. Body: superellipse exponent 2.7, rx = 1.14 R, ry = 0.88 R, shifted +0.06 R down.
- Body gradient `#FFFAF5` (top right) → `#DDCCBF` (bottom left). State tint: linear, bottom to top, state colour at 92 % × tint, fading to transparent at −0.25 ry. Radial shading (edge 20 % black), radial white 55 % highlight top right.
- Cheeks: two pink ellipses `rgba(255,120,150,.5 × blush)`, min blush 0.35, follow the gaze.
- Eyes: ink `#1A1412`, width 0.25 R, height 0.27 R, angular spacing ±0.37 rad, vertical tilt −0.12 rad. Projected onto a sphere (yaw, pitch, roll) with perspective foreshortening, clipped to the silhouette — this is what makes rolls work (eyes exit the top, return from the bottom).
- Gaze follows the mouse with lag (`tanh(dx/260)`, `tanh(dy/200)`, exponential smoothing). Random blink every 2.2–5.4 s; double blink 22 % of the time.
- Mini-buddies: same engine, body tinted with agent colour, smaller badges.
- Canvas: large 230 pt × 2 (Retina); mini 76 pt × 2.

### States (`STATES`)

| Key | Label | Colour | Tint | Eyes | Badge | Detail |
|---|---|---|---|---|---|---|
| `idle` | Idle | `#E6E9EE` | 0 | pill | none | |
| `working` | Working | `#50ABFB` | 0.72 | pill | animated "•••" pill | |
| `thinking` | Thinking | `#B888FA` | 0.72 | pill | "•••" | looks up and to the right |
| `searching` | Searching | `#8D9BFF` | 0.72 | pill | "•••" | eyes sweep left to right |
| `approval` | Waiting for your go-ahead | `#D69715` | 0.78 | wide | "!" | small looping hops |
| `question` | Asking a question | `#15B9CC` | 0.75 | pill | "?" | head tilted 0.17 rad |
| `error` | Error | `#FB7570` | 0.78 | flat | red dot | horizontal shake on entry |
| `finished` | Finished | `#14C37C` | 0.35 | happy (arc) | green dot | full roll 950 ms + sparkles |
| `ratelimit` | Rate limit reached | `#F38230` | 0.72 | tired | orange dot | sweat drops |
| `sleeping` | Sleeping | `#94A3B8` | 0.32 | closed | none | breathing, rising "z"s |
| `dizzy` | Dazed | `#EE74B3` | 0.7 | spirals | none | double roll 1.3 s |

Halo: radial gradient in state colour, opacity 0.2–0.6 by state (`glow`, `go`), blur 6.

Real-event mapping: `INTEGRATIONS.md`. `sleeping` = no task for 10 min and island opened manually. `ratelimit` = usage limit reported by Claude Code.

### Emotes (`EMOTES`) and real triggers

| Emote | Eyes | Extra | Sound | Trigger |
|---|---|---|---|---|
| Love | hearts `#FF4D6D` | cheeks at full, rising hearts | `love` | mouse still 1.9 s over the buddy |
| Surprised | small dots | hop + widened eyes | `pop` | grabbed |
| Proud | stars `#F7B32B` | stars, head back | `proud` | search result shown |
| Wink | one eye closed | head tilted | `wink` | mail sent, window grabbed |
| Yawn | tired then closed | vertical stretch, "z" | `yawn` | just before `sleeping` |
| Happy | arcs | cheeks | — | after a decision, after swallowing a file |
| Annoyed | tilted slits | purple halo `#A855F7` | `annoyed` | a slap |

### 7b. Buddies

Picked in Settings → Buddy. Twelve, each a `BuddyDesign` under `apple/Packages/BuddyEngine/Sources/BuddyEngine/Buddies/`: Luna (moon), Chip (robot), Wisp (ghost), Miso (cat), Sol (sun), Hoot (owl), Ember (flame), Sprout (cactus), Pixel (terminal), Kai (a guy in a wig and glasses), Memo (a paperclip), Bruk (an orc in a horned helmet). Reference: `docs/design/animations/buddy-roster.html` + `buddies.js`. Shared: engine states, gaze, blinks, tweens. Own: shape, palette, eyes, silhouette, emote takes. Original squircle look survives as the legacy Starfy skin for integration pills.

- **State cue** (default **Ring + pip**):
  - **Ring** — follows the silhouette, dilated outward (ears, rays, antenna); moves with the state: spins while working, pulses when it needs you, dashed when paused.
  - **Pip** — dot with a vector symbol at the buddy's side; state never rests on colour alone.
  - **Glow** — original halo + badge.
  - **None**.
- **Tint body with state**: off by default; buddy keeps its colours.
- **Colours**: every palette entry overridable per buddy, resettable. Stored in `BuddySettings` (UserDefaults).
- **Emotes**: eleven shared (love, surprised, proud, wink, yawn, happy, annoyed, laugh, sad, confused, dance), each played its own way. Plus one or two signature emotes per buddy (`BuddyDesign.signatureEmotes`) — e.g. Miso's purr, Kai's wig flip, Memo bending into a "?".
- **Moments** — own greeting and file drop per buddy (`GreetMoments`, `DropMoments` in `apple/Packages/BuddyEngine/Sources/BuddyEngine/Moments/`, from `docs/design/animations/buddy-moments.html`). Island's part shared, so every buddy fits the same timing:
  - **Greeting** (4.1 s): island grows out of the notch → buddy's own entrance + hello → settles in the middle (3.0 s) → ring and pip appear (3.3 s) → folds into the compact ear. E.g. Luna rises like a moon over a starry card; Chip boots on its visor; Wisp's eyes open in the dark before boo; Miso peeks over the edge; Memo bends from straight wire into a clip.
  - **File drop**: during drag, buddy follows the file, locks on with a hop. On drop: buddy + file glide back to rest spot (0.39 s) → buddy takes the file its way (1.21 s) → slim progress bar fills rightward while buddy shows progress its way (stardust round Luna, bar on Chip's visor, Sol's rays lighting, Pixel's ASCII bar) → celebrates (0.77 s) → moves to the choices.

### Theme

Each buddy brings a light and dark theme from one colour of its body (`docs/design/themes/buddy-themes.html`): that colour's hue, chroma lifted to a minimum, lightness stepped until the accent holds 3:1 on a light page and 4.5:1 on a dark page and on the island. Recolouring that body part recolours the theme.

- Covers: Settings window (accent, selection wash, sidebar, page, every stock control); Usage charts' accent, meter track, heatmap ramp; buddy's GitHub message on the island.
- Never changes: state colours, agent colours, categorical chart series, the island's black.
- Menu bar icon stays a template image; alerts keep the system accent — macOS gives an app no runtime accent.

## 8. Interacting with the buddy

- **Hover** (expanded): blink, eyes ×1.08, `hover` sound. Still 1.9 s → Love.
- **Click** in compact/peek → opens. **Click** in expanded → slap: squash (70/130/170 ms), Annoyed 800 ms, purple halo, `slap` + `annoyed`.
- **3 clicks in under 1.7 s** → `dizzy` 3.3 s, `confused` view, `dizzy` sound, then previous view and state.
- **Drag buddy** (> 7 pt): Ø 54 floating buddy follows the cursor (Surprised + `pop`); notch one disappears. Drop on another app's window → **attach** (INTEGRATIONS §4). Elsewhere → back to the notch in 420 ms, shrinking.
- **Drag a file** from Finder toward the notch (±220 pt around centre, down to 26 pt below the island) → `upload` view; buddy follows and looks at the file, locks on with a hop when close. Green outline + wash while over it.
- **Drop**: buddy's own file drop (Moments, §7b) — `uploading` view, `tick` every 10 % of progress, `approve` sound, then `choose`.
- Several files: same flow, label "3 files".

## 8b. Scenes

Buddy now and then leaves the notch for something small on the desktop, or plays inside the island. Reference: `docs/design/animations/scenes.js` + `buddy-scenes.html`. Code: `apple/Luna/Features/Scenes/Live/`; overlay: `apple/Luna/Features/Scenes/Views/`.

- **Stages**:
  - **Desktop** — one clear panel per screen, only during a scene; above the menu bar, under the island, so the buddy emerges from under the notch. Scenes see display frames, window frames (bounds only, never titles or contents), pointer. Windows re-read twice a second; pointer read live. Windows are ledges to stand on and can be ducked behind.
  - **Island** — opened as `IslandView.scene`. One panel on the island's screen, above the island, clipped to it; a firefly stands in for an outside pointer.
  - **Which screens draw** — only those the scene lands on. Each frame the director computes where the buddy (three of its sizes around it, its shadow below), card and every prop draw (a prop declares `SceneProp.bounds`), pads it, publishes touched screens (`SceneDirector.touched`). Others keep their panel (buddy can cross over) but canvas sleeps and no card is built. A screen the scene leaves draws ¼ s more; a prop without bounds makes every screen draw.
- **Size**: ~64 pt on desktop, 46 pt in island. Scenes last 5–12 s.
- **Scene set**, every buddy:
  - five shared: peek, nap, chase the pointer, Dock trampoline, visit the other display;
  - one or two signature;
  - island idle life: read, juggle, sweep, + one signature.
- **Messages** — event scenes only. Buddy carries a prop (placard, envelope, stopwatch) to the pointer, lowers it; a card opens beside it:
  - source with icon and accent;
  - message, typing itself in;
  - two answers + ×;
  - 7 s countdown, paused while the pointer is on the card.

  Events:
  - **morning hello** — first wake or unlock between 05:00 and 12:00, once a day;
  - **long task done** — Claude Code turn ≥ 5 min;
  - **GitHub waiting** — whatever `GitHubActivity.say` would have said;
  - **focus break** — focus session ended.

  **Bring messages** off → these show in the island as before.
- **When** (`SceneTriggers`):
  - random, at chosen frequency: Off, Now and then (20–40 min), Often (5–10 min);
  - events as they happen;
  - on demand: Settings → Buddy → Try a scene;
  - idle life after 3 s of an open island with nothing to show.
- **Never out**:
  - focus session, pending approval or question, screen sharing → scene held back; events wait their turn.
  - Screen sharing detected best effort: a meeting app's floating window = a share.
  - Full-screen app or typing (key in last 2.5 s) → scene plays in the island. A desktop scene already out goes home; an unanswered message returns in the island.
- **Touching it**:
  - click → reacts;
  - drag carries it; on release a hopper falls onto what's below, a floater drifts;
  - × beside its head (shown when pointer near) shoos it home.

## 9. Sounds

`apple/Luna/Resources/sounds/*.wav` (48 kHz, 16-bit stereo), rendered by `scripts/notch/make-sounds.py` from short recipes (plucks, bells, glides, filtered noise), each at its mix level (`LEVEL`).

- **Default player volume 0.12**; settings slider 0–0.2.
- Preloaded `AVAudioPlayer`s (zero latency); sounds may overlap.
- Mutable from island header and settings (persisted).

| Event | Sound |
|---|---|
| peek / greeting | `peek` + `greet` |
| opening / closing | `open` / `close` |
| buddy hover / small UI click | `hover` / `blip` |
| slap / annoyed / dazed | `slap` / `annoyed` / `dizzy` |
| working / thinking / searching | `work` / `think` / `search` |
| permission / question / error / rate limit | `approval` / `question` / `error` / `rate` |
| finished | `finish` |
| decision confirmed, upload done | `approve` |
| file swallowed / progress | `gulp` / `tick` |
| sending (prompt, mail) / window attached | `send` / `attach` |
| emotes | `love`, `pop`, `proud`, `wink`, `yawn`, `sleep` |

Silent updates make no sound (task ticker, session state changes unless an alert).

## 10. Menu bar and settings

- **Menu bar item**: chosen buddy's silhouette with eyes cut out, 24 × 18 pt template image; changes with the buddy.
- **App icon**: Eclipse, the black island passing in front of the moon, with two eyes. Settings → General picks the running app's icon (Eclipse, Two Dots, Island), shown in the Dock while a Luna window is open, in About and in alerts; Finder/Launchpad icon stays Eclipse, since macOS has no alternate app icons. The menu bar icon follows the buddy. All from `docs/design/icons/buddy-icons.html`.
- **Menu**: Open the notch, Run the demo (⌃⌥⌘D), Settings…, Check for Updates… (direct build), Debug ▸ (force each view, state, emote; add fake tasks), Quit. The app menu, while a Luna window is open, has Check for Updates… after About Luna.

Settings window (SwiftUI, plain):
- Assistant: the chat's engine (Auto, On this Mac only, Claude), Apple's Private Cloud for longer things (macOS 27), Apple Intelligence's status, Ask Luna (Hold to ask, its shortcut), Chat's keys (Open Chat ⌃⌥O, Talk to Chat ⌃⌥V held, each on or off with its shortcut), the optional Claude API key (Keychain). See INTEGRATIONS §5 and §10d.
- Claude Code: the luna mod — status, Install / Update / Uninstall (Settings → Mod).
- Buddy (Settings → Buddy): buddy, state cue, tint body with state, colours, scene frequency, Bring messages, Try a scene; live stage to try states and emotes.
- Sound on/off, volume. Auto-close (default 15 s). Away delay (default 3 min). Both drive `IslandStateMachine` via `applySettings(autoClose:absence:)`.
- Launch at login (`SMAppService.mainApp`).
- General → Updates (direct build only): the version and its channel ("0.2.0-beta.1 (65) · Beta"), Check automatically (Sparkle's own setting, which it asks about once), Check Now. Off in a Debug build and the test host, which say so. See docs/notch/RELEASING.md.
- Island Pills: preview of the pill row; per integration a row with logo, key-saved status, Set Up…, toggle (four slots besides Claude Code). Settings uses each integration's official colour and logo (thesvg.org); the island keeps its own pill colours — four of those brands are black or white.
- Project name aliases and colours.

## 10b. Agents window

A third surface beside the island and Settings: menu bar → **Agents** (⌘⇧B), 1100 × 680 minimum, direct build only. Luna starts Claude Code and Codex sessions on the CLIs' own sign-in (no API key) and talks to them there: sessions by folder on the left (the terminal sessions the mod reports included), one thread in the middle, a Changes · Shell · Session inspector on the right. The first message in the hero composer starts a session; `/` opens the session's slash commands. A Claude permission request or question shows as a card in the thread and on the notch at once; either answers it. `docs/notch/AGENTS.md` has the mechanism and the design; `docs/design/agents/agents-page.html` the study.

## 10c. Write with Luna

A writing and speaking coach on Apple Intelligence (Foundation Models, on this Mac; Private Cloud Compute on macOS 27 for long text). Writing never goes to Claude. macOS 27 already underlines typos as you type; Luna does not draw underlines of its own.

- **Polish (⌃⌥W).** Reads the selection in the app in front (Accessibility, direct build); a selection Accessibility can't read (Slack, VS Code, browsers) is copied with ⌘C and the clipboard given back; nothing selected → the clipboard. Never a password field, never an app on Settings → Writing's never-read list (password managers by default). A card opens under the selection, or under the pointer: a non-activating `PolishPanel`, so the app stays active and Replace writes back into it. Settings can show it in the notch instead (`.write`).
- **How a polish runs.** `NSSpellChecker`'s fixes show at once. Apple's model writes the corrected text; `WordDiff` reads the fixes off the difference, exactly on the user's words; a correction that kept under 60 % of the words is a rewrite and is dropped. A second call explains the numbered changes (kind, one-line reason, a stable rule). Every fix starts on: ⌫ drops the one in focus, ⏎ replaces, ⌘⏎ pastes, ⌘C copies, esc closes. Long text on the Mac goes a paragraph at a time (`Chunker`).
- **Rewrite (⇥).** Tones 1–6: friendlier, professional, shorter, clearer, confident, translate. The app sets the starting tone (Mail professional, Slack friendlier). `FactGuard` refuses a version that adds a name, number, day or link; up to three versions.
- **Speak (hold ⌃⌥Space).** `SpeechAnalyzer` + `SpeechTranscriber`, on device, only while the key is held; nothing recorded. Dictate: `FillerCleaner` removes fillers, openers, repeats and on-the-fly corrections; the model's tidy is kept only when `TidyGuard` finds the words kept; Insert types at the caret. Practice (menu bar → Practice Speaking…): pace, fillers, longest pause, repeats from the word timings (`SpeechMetrics`), a stronger version and a tip, and read-aloud marking the words not heard.
- **Coach.** Counts of fixes taken by rule per day (`WritingPatternRecord`, `WritingActivityRecord`, schema V2), never the text; one short example per rule only with "Keep short examples" on. Once a calendar week Home's Up next offers "Your writing week" (`RecapSchedule`); the `.coach` view lists the rules that came back most, a lesson on the first, three drills checked by `DrillCheck`; "I know this one" mutes a rule.
- **App Store build.** No Accessibility: ⌃⌥W checks the clipboard, Right-click → Services → Polish with Luna opens the card on a selection, results are copied. Shortcuts and Spotlight: Polish Text, Rewrite Text (App Intents), both builds.

## 10d. Luna Actions

Ask Luna to do things in words: "put Safari on the left", "arrange my windows", "move Xcode to the other display", "park Slack", "bring back Slack", "put back my Writing desk", "save this as a desk", "focus for 50 minutes on my Writing desk", "stop the focus", "undo that". Luna asks what it still needs, shows where everything goes, and does it only when you press. Replies are text; nothing is spoken back.

- **Asking.** Hold ⌃⌥A (a Carbon hotkey: no permission, both builds) and speak; let go to send. Or hold the mic in the chat's field, or click it: a click starts a take that the next click ends, a minute at most (`AskVoice.latchedLongest`). The microphone runs only while held or so latched (`AskVoice` over its own `SpeechSession`, never at the same time as Writing's ⌃⌥Space, either way round), and a held take ends itself at 300 s. A press under 0.4 s, or a take with no word in it, is nothing. While Chat shows, ⌃⌥A types what was said into its field instead, as Talk to Chat does (below).
- **Understanding.** Every message typed in Chat goes to the model first, like a spoken one, as a `LunaRequest` (intent, scope, style, app, zone, desk, apps, minutes; every field optional, never guessed). A question goes on to the chat unchanged, at the cost of one short call. The engine is the chat's (`AssistantRouter`): Apple's model, on this Mac, whose schema can name only the apps on screen or parked and the saved desks; or Claude, only when the router answers with Claude, sent the words and those names and nothing else (one forced `luna_request` tool call) — so while Claude answers, every message typed and every request said reaches Claude first. Neither → "Luna Actions need Apple Intelligence or Claude." with Settings….
- **Ask.** `RequestPlanner` turns a request and the screen (`WorldSnapshot`: each window's app and frame, never its title) into a question, a plan or a refusal. A question offers up to four choices Luna built, keyed 1–4 or clicked, with a picture each: How should I arrange them? (One in front, Even grid, Side by side, the first saved desk), Which window?, Where should Safari go? (left, right, maximize, center, each with its shortcut), Which desk?, Which app should I park?, Which should I bring back? Holding ⌃⌥A over a question answers it in words.
- **Show.** The plan is drawn on the real screen before anything moves: a footprint in the buddy's colour for every window that will move, with its app's name (`PlanFootprints`), and one line per window in the notch ("Safari → left half", five shown, then "and N more"). "Nothing has moved yet." An arrangement offers Other ways ⇥, back to the question.
- **Do.** ⏎ or Move them (Do it, for a plan with no moves) runs it, a window a turn, through snapping's apply path, with the snapping gap; parking through the shelf; focus through the Pomodoro, with a one-off length and a named desk put out instead of Settings' focus desk (Settings → Focus is unchanged). Done says the buddy's line ("4 windows, even grid."), names an app whose window didn't move, and offers **Undo ⌃⌥Z** for the whole group and **Save as desk** (⌘S, on the next free key). The undo lasts while the arrangement is fresh: any other move of a window ends it, and Snapping's own ⌃⌥Z works on single windows again.
- **Keys** (the island's, only while Ask shows): esc cancels at any step (the footprints go, nothing moved); 1–4 picks; ⏎ confirms; ⇥ other ways; on done, ⌃⌥Z undo, ⌘S save, ⏎ or esc close. A click in another app lets go of a question or a preview.
- **Nothing to do** says why in one line: "There's only one display.", "Safari is already there.", "Nothing is parked.", "A focus is already running."
- **Refused, with where to do it instead:** approving a Claude Code request ("Approve it in the notch, with your own click."), sending email ("Drop the file on the notch and press Send."), closing, quitting or deleting ("Do it in the app itself."), typing into an app ("Hold ⌃⌥Space to dictate where your cursor is."). No Accessibility → "Luna needs Accessibility to move windows." (Settings → Snapping).
- **Views.** `ask` at read height (listening: the wave, the words grey until they settle; thinking: what was heard and the typing dots; asking; preview; running) and `askDone` at glance height (done, refused, failed). Buddy on the rail, content at x = 106. The lit row, the dots and the footprints are the buddy's colour (`SnapAccent`); its name over the done line is its voice. `docs/design/island/island-redesign.html#ask` draws them.
- **Settings → Assistant → Ask Luna.** Hold to ask (on by default) and its shortcut, refused when a snapping command, a layout, the island's, Writing's or one of Chat's keys already has it ("Snapping's Undo already uses ⌃⌥Z. Pick another.") and when macOS or another app holds it.
- **Chat's keys** (Settings → Assistant → Chat, both on by default, each refused like Ask's). **Open Chat** (⌃⌥O) opens the island on Chat with the caret in the field. **Talk to Chat** (⌃⌥V, held) opens Chat already listening, the wave in the field; let go, what was said is typed after the draft (one space between) and nothing is sent until ↩. A tap leaves the draft as it was. It is a take like ⌃⌥A's (`AskController`, one microphone owner): refused while another runs, either way round, capped the same, dropped if Chat leaves mid-take, and no model is asked.
- **App Store build.** ⌃⌥A, the mic and focus work; a request that moves, parks or puts back windows says "Moving windows needs Luna's direct build." The sandbox cannot drive other apps.

## 11. Milestones

Each ends with build + capture + comparison against the references + commit (CLAUDE.md).

- **M0 Base**: check Xcode (`xcodebuild -version`), XcodeGen, `git init`, `project.yml`, agent app that launches with placeholder content. Debug menu.
- **M1 Island**: panel, notch detection, the 4 modes, §3 rules, click-through, §4 animations, fake data.
- **M2 Buddy**: port `Bot`, every state and emote, mini-buddies, halo, badges, particles, hands. Paused when hidden.
- **M3 Views**: every §5 view, ticker, dots, column, shared element, washes. Compare against `docs/design/island/island-redesign.html`.
- **M4 Sounds**: wire §9, sound settings.
- **M5 Claude Code**: hooks, approvals, questions, jump to terminal (INTEGRATIONS §1).
- **M6 n8n**: polling, errors, retry, opening (INTEGRATIONS §2). Removed October 2026, with Cal.com.
- **M7 Files**: drag and drop, prompt about a file, mail via Mail (INTEGRATIONS §3, §6).
- **M8 Windows + search**: attach, capture, URL, Claude API with web search, result view (INTEGRATIONS §4, §5).
- **M9 Polish**: demo mode (DEMO.md), full settings, launch at login, screen without a notch, CPU/RAM measurements, final visual comparison pass.

## 12. Acceptance criteria

- Side by side with the prototype: no visible difference in buddy, colours, timings, sounds.
- No click ever lost to the transparent window.
- A Claude Code session is never blocked by the app (closed, crashed, slow → terminal takes over).
- Hidden ≈ 0 % CPU (measured 0.7 %: 10 Hz notch-rect poll, nothing else); compact < 3 %; memory < 100 MB.
- Demo (⌃⌥⌘D) filmable in one take, no intervention.
