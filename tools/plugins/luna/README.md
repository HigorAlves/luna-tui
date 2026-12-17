# luna — the Claude Code mod for Luna

Connects every Claude Code session to [Luna](https://github.com/HigorAlves/luna), the notch companion for macOS:

- session activity drives the buddy and its notch pill: model, context fill, cost, the plan's rate limits;
- permission requests and Claude's questions answered with a click in the notch;
- a prompt typed in the notch goes to the session as if typed in the terminal, optionally with a file dropped on the notch;
- Claude gets an `mcp__luna__notify` tool to tell you something in the notch;
- while Luna's session tools and the Luna machine's tickets are both on (Labs), Claude can read tickets, pull requests, Jira, Slack and the backlog through Luna, and propose tickets, comments and replies: each proposal is a card in Luna, and nothing is sent until you press it;
- `/luna focus`, `/luna stop`, `/luna show`: start or stop a Pomodoro, or open the session in the notch — even mid-turn.

A [Claude Code mod](https://code.claude.com/docs/en/plugins/mods/overview): JavaScript inside Claude Code, talking to Luna over `~/Library/Application Support/Luna/luna.sock`. Reaches nothing else — no network, no telemetry. Luna not running → Claude Code behaves exactly as without the mod.

## Install
Requires Claude Code 2.1.287+.

Easiest: Luna's **Settings → Claude Code → Mod → Install Mod** (installs the copy built into the app). The App Store build shows the two commands to paste instead. From a terminal:

```
claude plugin marketplace add HigorAlves/luna
claude plugin install luna@luna
```

Both marketplaces are named `luna`: remove the other one first (`claude plugin marketplace remove luna`).

With the mod installed, Luna's settings hooks (`luna-hook`) are no longer needed: Luna ignores their duplicates meanwhile, and the Mod pane offers to remove them.

## Develop
```
claude --plugin-dir tools/plugins/luna     # load this copy for one session, reloaded on save
claude plugin test tools/plugins/luna      # tests/luna.test.ts
claude plugin validate --strict tools/plugins/luna
```

Protocol and design: `docs/notch/MODS.md` in the repository.

## License

PolyForm Shield 1.0.0 — https://polyformproject.org/licenses/shield/1.0.0 (full text: `LICENSE` in the repository).

Required Notice: Copyright 2026 Higor Alves (https://github.com/HigorAlves/luna)
