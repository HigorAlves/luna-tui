// The port to the freeze windows: `FreezeSource` (in `ship/freeze.ts`) is the interface; the adapter builds one from a repository's settings.
import type { Policy } from "@hardness/domain/projects";

import type { FreezeSource } from "@application/ship/freeze.ts";

export interface FreezePort {
  /** The freeze windows of the repository's settings (`freeze[]`), kept by the machine, never a card's workspace. */
  settingsFreeze(policies: { for: (repoPath: string | null) => Promise<Pick<Policy, "freeze">> }): FreezeSource;
}
