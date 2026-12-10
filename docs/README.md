# Docs

| Page | What it answers |
|---|---|
| [install.md](./install.md) | Prerequisites, quick start, checks |
| [architecture.md](./architecture.md) | The pipeline stages, the layer packages, factory mode |
| [configuration.md](./configuration.md) | Every environment variable, credentials, images |
| [api.md](./api.md) | HTTP routes and an example session |
| [contributing.md](./contributing.md) | Running the checks, opening a PR |

For the board (the Rust TUI): [`apps/board/README.md`](../apps/board/README.md).

## Runbooks

| Runbook | When |
|---|---|
| [upgrade-a-model.md](./runbooks/upgrade-a-model.md) | A new Claude, OpenAI or Jev model, or a runtime SDK bump |
| [verify-the-engine-relay.md](./runbooks/verify-the-engine-relay.md) | Run the real smoke test of the Claude credential relay, read its output, roll back |
| [turn-on-gvisor.md](./runbooks/turn-on-gvisor.md) | Install `runsc` and run untrusted cards under gVisor |
| [token-economy.md](./runbooks/token-economy.md) | See what the token economy learned, drop a fact, approve a tool mask, import old runs, or read a loop guard stop |

## RFCs

Design proposals. The numbers follow the order in which the authors wrote them. Each one says its status at the top. 0002 to 0004, 0007, 0009 and 0011 end with notes on what the team built and how it differs.

| RFC | What it proposes |
|---|---|
| [0001](./rfcs/0001-own-the-factory.md) | Run every stage through the Agent SDK from this repo, with no orc dependency |
| [0002](./rfcs/0002-native-agent-runtimes.md) | Three native runtimes: Claude through its SDK, Codex through eve, Jev through TypeSafe's SDK |
| [0003](./rfcs/0003-upgradable-harness.md) | Pinned models, conformance, replay evals and staged rollout, so upgrades are routine |
| [0004](./rfcs/0004-harness-for-luna-notch.md) | luna-tui as the harness for Luna Notch: the notch owns the ticket, the machine owns the run (superseded by 0015) |
| [0005](./rfcs/0005-software-factory-v1-5.md) | Software Factory v1.5: typed decisions at every gate, a Plan stage, a video Evidence Pack and a maintenance loop in Ship |
| [0007](./rfcs/0007-token-economy.md) | Token economy: a loop guard, learned repo facts and tool pruning, ported from TokenEconomizer |
| [0009](./rfcs/0009-sandbox-state-of-the-art.md) | Sandbox state of the art: dropped capabilities, secrets as files, a credential relay, a machine policy, trust and devcontainer images |
| [0011](./rfcs/0011-small-agent-teams.md) | Small agent teams: effort per run, config proposals, a plan council, a question council and a foreman |
| [0014](./rfcs/0014-parallel-build.md) | Parallel writers, run slots and progress-based stops: caps that grow with the work, one ceiling in money for a card, and two writers for a big plan |
| [0015](./rfcs/0015-headless-backend-for-luna-notch.md) | luna-tui as the headless backend for Luna Notch: the machine owns tickets, the planner, GitHub, Jira and Slack; the notch is its client ([contract](./rfcs/0015-contract.md)) |
| [0017](./rfcs/0017-atlas-repository-documentation-and-migration.md) | Atlas: six agents document a set of repositories and plan their migration to the company standard; code links the repositories and orders the waves; pull requests and Jira tickets wait for a yes |
