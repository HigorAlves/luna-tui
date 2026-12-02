import type { FreezeSource } from "../../application/freeze.ts";
import type { Policy } from "../../domain/policy.ts";

/** The freeze windows of the repository's settings (`freeze[]`), kept by the machine (RFC 0015, B9), never a card's workspace. */
export const settingsFreeze = (policies: { for: (repoPath: string | null) => Promise<Pick<Policy, "freeze">> }): FreezeSource => ({
  windows: async (repoPath) => (await policies.for(repoPath)).freeze,
});
