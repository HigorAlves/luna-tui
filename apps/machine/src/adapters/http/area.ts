// One area of the API: what its factory in bootstrap/areas returns. The app mounts its routes after the core ones, in the array's order.
import type { CapabilityArea } from "@hardness/contracts";
import type { Context, Hono } from "hono";

export type { CapabilityArea } from "@hardness/contracts";

/** A loop a domain runs: a poller, a socket, a timer. */
export interface AreaLoop {
  /** Said in the log when it does not start or stop. */
  name: string;
  /** May be called again after `stop`. A failure is logged, and never stops the machine from serving. */
  start(): void | Promise<void>;
  stop(): void | Promise<void>;
}

export interface Area {
  id: string;
  // biome-ignore lint/suspicious/noExplicitAny: a router of any schema
  routes?: Hono<any, any, any>;
  /** Started once the API serves, stopped before the machine does. */
  loops?: readonly AreaLoop[];
  /** Read on each `GET /capabilities`; absent, the area adds nothing to the settings' own entry of the same id. */
  capabilities?: () => CapabilityArea | Promise<CapabilityArea>;
  /** The area's own errors as answers; null leaves the error to the next area, then to the app. */
  onError?: (error: Error, c: Context) => Response | null;
}
