<div align="center">
<img src="../apps/site/public/icon.png" width="112" alt="Luna's icon">

# Luna

**A software factory on your Mac. The notch app shows its work. You keep the final say.**

</div>

Luna is a local dev harness for working with AI coding agents. A machine moves
each ticket through a fixed pipeline. It runs agents in throwaway Docker
containers: Claude by default, Codex where you pick it. It stops at approval
gates, so you stay in control. Luna, the macOS app in [`apple/`](../apple/),
lives in your notch: it shows the tickets, the gates and the agents, and you
answer from there. For stage-by-stage detail, read [docs/architecture.md](../docs/architecture.md). The roles, prompts and guardrails live in [`apps/factory/`](../apps/factory/).

## Install

### 1. Set up the machine

```bash
make setup    # tools, credentials, integrations, then starts the machine
```

By hand, run `make tools`, then `pnpm install` and `pnpm start`. It builds the stage images, then starts Postgres and the machine on http://127.0.0.1:4318. To work on the harness itself, run `pnpm dev`. It runs the machine on your host with hot reload. For prerequisites and checks, read [docs/install.md](../docs/install.md).

### 2. Open the app

```bash
brew install xcodegen
make app-run    # builds Luna.app into apple/build and launches it
```

The app needs macOS 26 and Xcode 27. In Luna, connect it to the machine: Settings → Harness. Read [docs/notch/README.md](../docs/notch/README.md) for what the app does.

## Make commands

`make setup` is the one-command way to set up Luna. It walks you through every step. Run any target on its own too. Details are in [docs/install.md](../docs/install.md).

| Target | What it does |
|---|---|
| `make help` | Every target, in groups; `make help Q=<word>` shows only the ones that hold the word |
| `make setup` | Everything, step by step: tools, credentials, integrations, the machine, your repos |
| `make doctor` | Check tools, credentials, integrations and the running machine |
| `make tools` | Install the tools Luna needs (Homebrew) |
| `make credentials` | Engine credentials (Claude, Codex, OpenAI, Jev), the API token, GitHub |
| `make integrations` | Jira, the Slack inbox and machine settings, into `.env` |
| `make up` | Build the stage images and start Postgres + the machine (pnpm start); `make update` takes the newest commit first |
| `make down` | Stop the machine and Postgres, keeping their data |
| `make check` | Every check a pull request runs: types, tests, build, layers, scripts, release tools |
| `make app-run` | Build the macOS app (Luna, the notch) and launch it. `make help` lists the other `app-*` targets |

## Docs

| Page | What it answers |
|---|---|
| [docs/README.md](../docs/README.md) | The index |
| [docs/architecture.md](../docs/architecture.md) | Pipeline stages, the hexagonal layout, factory mode |
| [docs/configuration.md](../docs/configuration.md) | Every environment variable |
| [docs/api.md](../docs/api.md) | HTTP routes and an example session |
| [docs/contributing.md](../docs/contributing.md) | Running the checks, opening a PR |
| [docs/notch/README.md](../docs/notch/README.md) | Luna, the macOS notch app in `apple/` |

Packages (`@hardness/*`), env vars (`HARDNESS_MACHINE_URL`) and `~/.config/hardness/` still say `hardness`. Renaming them is a separate change. The product name is Luna.

## Contributing

We welcome issues and pull requests. Read [docs/contributing.md](../docs/contributing.md). A first pull request asks you to sign the [CLA](../CLA.md).

## License

Source-available, not open source: [PolyForm Shield 1.0.0](../LICENSE). The name, the buddies, the icons and the sounds are covered by [LICENSE-ASSETS.md](../LICENSE-ASSETS.md).
