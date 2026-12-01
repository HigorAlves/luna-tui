# Luna TUI: rules for agents working in this repo

## Every model call goes through a pack, an engine and a native runtime

The point of this project is that everything runs locally, on the user's own subscriptions (the Claude token, the Codex login) unless they opt into a metered key. So:

- **Claude models run only through the Claude Agent SDK** (`apps/factory/src/runtimes/claude/`), on the subscription token first (`ANTHROPIC_API_KEY` is the fallback `loadCredential()` has). Never add `@anthropic-ai/sdk`, a `fetch` to `api.anthropic.com`, or `eve/models/anthropic`. The one exception is the egress proxy's relay (`apps/machine/runner/egress/proxy.ts`): it forwards the SDK's own calls and starts none.
- **Every other agent model runs through eve** (`apps/factory/src/runtimes/eve/`): `codex:*` engines on `chatgpt()`, the local Codex login; `openai:*` engines on `OPENAI_API_KEY`, opt-in.
- **Jev runs only in `apps/factory/src/runtimes/jev/`**, and only for decision packs: through TypeSafe's SDK (`@typesafe-ai/sdk`, `TYPESAFE_API_KEY`) or the AI SDK's decision API on the Vercel AI Gateway (`experimental_decide` from `ai`, `AI_GATEWAY_API_KEY`, preferred when set). It is the metered path: opt-in through either key, priced in the model catalog, and Luna works the same without it.
- **An SDK is imported only inside its own runtime folder**, and no source file outside `packages/contracts/src/models.ts` names a model ID (`packages/contracts/src/engines.test.ts` checks): a pack names engines (`packages/contracts/src/engines.ts`, such as `claude:haiku`), an engine names a catalog model. The pack sets the default effort; a repo may override it in `luna.yaml` `effort:`, and an eval run may set it (`StageInput.effort`).
- **Every integration that needs a model is a pack.** An agent pack is a role in `apps/factory/roles/<role>/role.md` (a `description:` frontmatter, then the body; an optional `eve.md` beside it is appended on eve runs), a prompt template in `apps/factory/prompts/<pack>.md`, and an entry in `packages/contracts/src/packs.ts` (engines, effort, turns, access, answer schema). A decision pack is an entry with typed questions (`packages/contracts/src/questions.ts`) and no role or prompt. Either runs in the stage container through `apps/factory/src/main.ts`, which hands it to its engine's runtime; the machine passes only that engine's credential (for Claude, a placeholder: the egress proxy's relay holds the token). The Slack triage pack (`slack_triage`) is the reference for a pack that is not a pipeline stage.
- **Cheap work still goes through a pack**, on `claude:haiku` with `effort: "low"` and a small `maxTurns`; do not reach for an API because a pack feels heavy.
- **External services** (GitHub, Slack, Jira, …) are talked to from the machine through a port in `apps/machine/src/application/<service>.ts` and an adapter in `apps/machine/src/adapters/<service>/`, with a `noToken…()` fallback. Their data reaches a model only as a pack's `StageInput`, or as the result of a bridged MCP tool that the machine called (RFC 0013).

## Keep the TUI's integrations

The machine keeps Jira, Slack and the PR loops. Luna Notch is their client ([RFC 0014](docs/rfcs/0014-headless-backend-for-luna-notch.md)). Never remove a loop because the notch has one: the notch's own clients go instead, one domain at a time.

Delete the TUI (`apps/board`), or anything that exists only for it, only after the user confirms (RFC 0014, B8). Until then it keeps working. No new feature goes into `apps/board`.

## Where things are

`docs/architecture.md` explains the pipeline, the hexagonal layout and how packs run on each runtime; `docs/configuration.md` lists every variable and credential; `docs/contributing.md` has the checks to run before a PR; `docs/runbooks/` the procedures (upgrading a model); `docs/rfcs/` the designs, each with notes on what was built.
