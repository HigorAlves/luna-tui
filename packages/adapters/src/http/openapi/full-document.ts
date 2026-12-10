// The whole API's OpenAPI document, every optional area switched on, built with no database or network:
// what `pnpm --filter @hardness/machine openapi` writes to apps/machine/openapi.json for frontends to
// generate clients from. A running machine's `GET /openapi.json` describes only the areas it has on.
import { Pipeline } from "@hardness/application/pipeline";
import { StubStages } from "@hardness/application/pipeline";
import { DEFAULT_POLICY } from "@hardness/domain/projects";
import { type AppDeps, createApp } from "../app.ts";
import type { Area } from "../area.ts";
import { Bus } from "../bus.ts";

/** Where a local machine answers (`pnpm start`); a client points its generated code at its own. */
const SERVER = "127.0.0.1:4318";

/** What the composition root hands over for the document: the areas it mounts (built over a machine no part of which is called) and the idempotency store they share. */
export interface OpenApiParts {
  areas: readonly Area[];
  idempotency: Required<AppDeps>["idempotency"];
}

export async function fullOpenApiDocument({ areas, idempotency }: OpenApiParts): Promise<Record<string, unknown>> {
  // The routes are only read, never called: no dependency below is ever used.
  const unused = {} as never;
  const pipeline = new Pipeline(new StubStages().runnerFor, { store: unused, git: unused, sandbox: unused, inline: true, policies: { for: async () => DEFAULT_POLICY }, hasConfig: () => true });
  // `Required`: a dependency added to the app and left out here does not compile, so its routes cannot go missing from the document.
  const everything: Required<AppDeps> = {
    db: unused, pipeline, bus: new Bus(),
    // As compose runs it: bound beyond loopback, published on 4318.
    access: { host: "0.0.0.0", port: 4317, publicPort: 4318, token: null },
    repoHealth: async () => [], approveBase: async () => ({ ok: true }), economy: unused, backlog: unused, tickets: unused, compliance: unused,
    stubs: new StubStages(), pulls: unused, prDesk: unused, prTasks: unused, taskDiff: unused, slack: unused, jira: unused, mcp: unused, runs: unused, screen: unused, configProofs: unused,
    watcher: unused, reposDir: unused, policies: unused, qaImage: true, sla: unused, shipView: unused, slaAll: unused, credentials: unused, engineBudgets: unused,
    repoSignals: unused, knownRepos: unused, chatRepos: unused, clock: unused, problems: unused, sandboxPolicy: unused, engineRelay: true, tracing: unused,
    about: unused, notes: unused,
    areas, idempotency, resolveRepo: async () => null,
  };
  const app = createApp(everything);
  const response = await app.request("/openapi.json", { headers: { host: SERVER } });
  if (response.status !== 200) throw new Error(`GET /openapi.json answered ${response.status}: ${await response.text()}`);
  return (await response.json()) as Record<string, unknown>;
}
