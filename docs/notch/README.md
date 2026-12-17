<div align="center">

<img src="../../apple/Luna/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png" width="112" alt="Luna's icon">

# Luna

**A small buddy in your MacBook's notch that keeps Claude Code from waiting on you.**

<img src="readme/hello-luna.gif" width="640" alt="Luna rising like a moon over a starry island, waving hi">

[![App](https://github.com/HigorAlves/luna-tui/actions/workflows/app.yml/badge.svg)](https://github.com/HigorAlves/luna-tui/actions/workflows/app.yml) ![macOS 26+](https://img.shields.io/badge/macOS-26%2B-black?logo=apple) ![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white) ![License: PolyForm Shield 1.0.0](https://img.shields.io/badge/license-PolyForm%20Shield%201.0.0-blue) ![GitHub stars](https://img.shields.io/github/stars/HigorAlves/luna-tui?style=social)

**[Get the beta](#get-luna) · [See it live](https://luna-sigma-nine.vercel.app/)**

</div>

---

## AI writes the code. You do the waiting.

Claude Code keeps stopping to ask: run this? which option? still there? The question lands in a terminal you aren't watching, and the session idles on a one-click answer.

Luna puts it in the notch:

<p align="center"><img src="readme/island-closed.png" width="720" alt="The closed island in the notch, showing a waiting approval: Allow"></p>

One click opens it: allow, pick an answer, or read what finished. Nothing pending → just the notch.

<p align="center"><img src="readme/island-asks.gif" width="680" alt="The open island asking for permission to run a command, then asking a question with three answers, then reporting a finished session"></p>

## Pick your buddy

<p align="center"><img src="readme/hellos.gif" width="984" alt="All twelve buddies greeting at once: a moon, a robot, a ghost, a cat, a sun, an owl, a flame, a cactus, a terminal, Kai, a paperclip and an orc"></p>

Twelve, each with its own shape, hello and colour theme. Luna rises like a moon, Chip boots up on its visor, Wisp says boo, Miso peeks over the edge, Hoot flies in, Ember catches a spark, Sprout pushes out of the soil, Pixel types `hello`, Sol puts on sunglasses, Kai loses his wig, Memo (a paperclip) notices you're starting your day, and Bruk the orc stomps in and catches his helmet. Switch in **Settings → Buddy**.

## One glance says what Claude is doing

<p align="center"><img src="readme/states.gif" width="880" alt="Luna in every state: idle, working, thinking, searching, finished, error, approval, question, rate limit, sleeping and dazed, each with its own ring and badge"></p>

| Ring | Means |
|------|-------|
| blue, spinning | Claude working |
| amber | needs your OK |
| cyan | question |
| green | done |
| red | something broke |

Same colours on every buddy. Eyes follow your pointer; poke it and it sulks, three pokes and it sees stars.

## Feed it a file

<p align="center"><img src="readme/drop-miso.gif" width="640" alt="A file dropped on the island; Miso the cat sits in the file as if it were a box while the upload fills, then hops out happy"></p>

Drop a file on the notch; each buddy takes it its own way (Miso sits in it: if it fits, it sits). Then send it to a Claude Code session, ask Claude about it, or email it.

## The rest of the island

<p align="center"><img src="readme/island-tabs.gif" width="680" alt="The open island's Sessions tab with three sessions and your plan's limits, then the GitHub tab with reviews waiting on you and your pull requests, then the Focus tab with the timer and your week"></p>

- **Every session at a glance**: what it reads, edits, runs; model, context fill, cost, your plan's limits. One click brings its terminal forward.
- **Approve and answer from the notch.** Requests from several sessions queue; nothing is ever answered for you.
- **Talk to a session** from the notch, with a dropped file if you like.
- **Chat with your buddy**, on Apple Intelligence on your Mac, or Claude with web search when you choose it. Drop your buddy on a window and it reads that window's text, only then.
- **Ask Luna to do it**: hold ⌃⌥A and say "put Safari on the left", "arrange my windows" or "focus for 50 minutes". Luna asks how, shows where every window goes, and moves nothing until you press; one Undo puts them back.
- **Write and speak better**: ⌃⌥W polishes what you selected or copied, each fix with its reason, on Apple Intelligence; hold ⌃⌥Space to talk and get clean text; a weekly coach teaches the mistakes you repeat.
- **Your other tools**: GitHub reviews waiting on you and your PRs' checks; Vercel deployments if connected. Buddy speaks up when a review is requested or a check fails — never while you focus or answer Claude.
- **Focus timer** with your last seven days; it can set out a desk of windows while you work.
- **Window snapping**: drag a window to the notch and eight cards hold every size (hold ⇧ to draw your own), or ⌃⌥S from the keyboard. Desks put every window back with ⌃⌥1–9; Fill the rest offers your other windows for the space left; app rules, and parking a window in the notch.
- **Light and private**: ~0 % CPU with the island closed, no account, no telemetry. Keys in your Keychain; Luna talks only to services you connect.

## Get Luna

1. **Download the beta** from [luna-sigma-nine.vercel.app/download/beta](https://luna-sigma-nine.vercel.app/download/beta): a disk image notarized by Apple. Open it, drag **Luna.app** to Applications, open. It updates itself after that (Settings → General → Updates, or **Check for Updates…** in the menu). Every beta is on the [changelog](https://luna-sigma-nine.vercel.app/changelog); collaborators also find each one on the repo's [releases page](https://github.com/HigorAlves/luna-tui/releases). Or build it:

   ```bash
   brew install xcodegen
   git clone https://github.com/HigorAlves/luna-tui.git && cd luna-tui
   make app-run                       # or: make app-generate && open apple/Luna.xcodeproj
   ```

2. **Connect Claude Code**: menu bar icon → **Settings → Claude Code → Mod → Install Mod**. Luna installs its `luna` mod via the `claude` CLI; the mod passes each session's events to Luna over a local socket and carries your clicks back.

3. **Optional**: an Anthropic API key for chat, and the integrations you use — same window.

> [!NOTE]
> Beta. Needs macOS 26 (Xcode 27 to build) and Claude Code 2.1.287+. No notch? Luna draws its own. Window snapping is direct-download only: the App Store sandbox forbids it.

> [!TIP]
> Luna closed or stuck → the mod steps aside and Claude Code carries on in the terminal as if Luna weren't there. Permissions are granted, and emails sent, only from your own click.

## Help build Luna

Native Swift 6, SwiftUI, AppKit; no third-party dependencies but Sparkle, which updates the direct download. Buddies are drawn in code on a `Canvas`, each starting as an HTML study under [`docs/design/`](../design/) — shape a buddy in the browser before touching Swift. Small enough for one head.

Good first changes:

- **An integration**: one poller under `apple/Luna/Features/Integrations/` turning a service's API into Home's *Up next*. Vercel's is the shortest.
- **A buddy's take on an emote** in `apple/Packages/BuddyEngine/Sources/BuddyEngine/Buddies/`, or a greeting or file drop in `apple/Packages/BuddyEngine/Sources/BuddyEngine/Moments/`, each ported from its study.
- **An issue**: [a bug](https://github.com/HigorAlves/luna-tui/issues/new?template=bug.yml) with repro steps, [an idea](https://github.com/HigorAlves/luna-tui/issues/new?template=idea.yml) for your buddy, or anything labelled [good first issue](https://github.com/HigorAlves/luna-tui/labels/good%20first%20issue) or [help wanted](https://github.com/HigorAlves/luna-tui/labels/help%20wanted).

Before a PR — tests, plus the mod's checks if you touched it:

```bash
make app-test
claude plugin validate --strict tools/plugins/luna && claude plugin test tools/plugins/luna
```

## License

Source-available, not open source: [PolyForm Shield 1.0.0](../../LICENSE).

- **Allowed**: read it, build it, run it — at home or at work — change it, fork it to send changes back.
- **Not allowed**: sell Luna or a fork of it, or ship anything that competes with it, free or paid, under any name.
- Name, buddies, icons and sounds: [LICENSE-ASSETS.md](../../LICENSE-ASSETS.md).

More: [contributing](../contributing.md) · [SPEC.md](SPEC.md) (behaviour) · [MODS.md](MODS.md) (mod protocol) · [apple/CLAUDE.md](../../apple/CLAUDE.md) (rules every change keeps, person or agent).

---

<div align="center">

Made by Higor Alves with Claude Code. Code: [PolyForm Shield 1.0.0](../../LICENSE). Name, buddies, icons, sounds: [Luna's own](../../LICENSE-ASSETS.md).

**If your buddy made you smile, a ⭐ helps.**

[Website](https://luna-sigma-nine.vercel.app/) · [Privacy](https://luna-sigma-nine.vercel.app/privacy) · [Terms](https://luna-sigma-nine.vercel.app/terms) · [Support](https://luna-sigma-nine.vercel.app/support)

</div>
