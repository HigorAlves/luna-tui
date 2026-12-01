// The live-only `*.changed` messages (RFC 0014): an area says that what a client listed changed, and the
// client reads the list again. One typed call each, so no area spells a message by hand.
import type { Invalidation, StreamMessage } from "@hardness/contracts";

type Of<T extends Invalidation["type"]> = Extract<Invalidation, { type: T }>;

export interface Invalidations {
  inbox(): void;
  notices(): void;
  floor(): void;
  backlog(): void;
  tickets(): void;
  compliance(): void;
  economy(): void;
  repos(): void;
  jira(site: string): void;
  slack(workspace: string): void;
  settings(area: string, rev: number): void;
  credentials(id: string): void;
  budgets(scope: Of<"budgets.changed">["scope"], id: string): void;
  job(id: string, state: Of<"job.changed">["state"]): void;
}

export function invalidations(bus: { publish(message: StreamMessage): void }): Invalidations {
  const say = (message: Invalidation) => bus.publish(message);
  return {
    inbox: () => say({ type: "inbox.changed" }),
    notices: () => say({ type: "notices.changed" }),
    floor: () => say({ type: "floor.changed" }),
    backlog: () => say({ type: "backlog.changed" }),
    tickets: () => say({ type: "tickets.changed" }),
    compliance: () => say({ type: "compliance.changed" }),
    economy: () => say({ type: "economy.changed" }),
    repos: () => say({ type: "repos.changed" }),
    jira: (site) => say({ type: "jira.changed", site }),
    slack: (workspace) => say({ type: "slack.changed", workspace }),
    settings: (area, rev) => say({ type: "settings.changed", area, rev }),
    credentials: (id) => say({ type: "credentials.changed", id }),
    budgets: (scope, id) => say({ type: "budgets.changed", scope, id }),
    job: (id, state) => say({ type: "job.changed", id, state }),
  };
}
