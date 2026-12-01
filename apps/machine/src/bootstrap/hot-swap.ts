// What a changed credential or setting does to the running machine. A credential: the domain's pollers stop, the pass under way ends, the client is
// swapped, they start again, and the change is said on the stream. A setting: the area's loops start or stop. The API's answer waits for it.
import type { CredentialKind, SettingsArea, StreamMessage } from "@hardness/contracts";

import type { DomainLoops } from "../application/domain-loops.ts";
import type { ServiceCredentials } from "../application/service-credentials.ts";
import type { Settings } from "../application/settings.ts";
import type { LivePorts } from "./live.ts";

export interface HotSwapDeps {
  settings: Pick<Settings, "onChange" | "enabled">;
  credentials: Pick<ServiceCredentials, "onChange">;
  /** Asks who the credential in use belongs to, in the background, when nobody has. Only for an area that is on: nothing is asked of a service that is off. */
  fill?: (kind: CredentialKind) => void;
  live: Pick<LivePorts, "apply" | "stale">;
  loops: Record<CredentialKind, Pick<DomainLoops, "swap" | "reconcile">>;
  publish: (message: StreamMessage) => void;
}

export function hotSwap({ settings, credentials, live, loops, publish, fill }: HotSwapDeps): () => void {
  const offCredentials = credentials.onChange(async ({ id, kind }) => {
    try {
      // A credential that is not the one in use (a second account, a Jira site beside the first) leaves the pollers alone.
      if (live.stale(kind)) await loops[kind].swap(() => live.apply(kind));
    } finally {
      publish({ type: "credentials.changed", id });
      if (settings.enabled(kind)) fill?.(kind);
    }
  });
  const offSettings = settings.onChange(async ({ area, rev }) => {
    try {
      if (isDomain(area)) await loops[area].reconcile();
    } finally {
      publish({ type: "settings.changed", area, rev });
      if (isDomain(area) && settings.enabled(area)) fill?.(area);
    }
  });
  return () => {
    offCredentials();
    offSettings();
  };
}

const isDomain = (area: SettingsArea): area is CredentialKind => area === "github" || area === "jira" || area === "slack";
