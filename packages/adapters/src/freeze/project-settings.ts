import type { FreezeSource } from "@hardness/application/ship";
import type { Policy } from "@hardness/domain/projects";

/** The freeze windows of the repository's settings (`freeze[]`), kept by the machine (RFC 0015, B9), never a card's workspace. */
export const settingsFreeze = (policies: { for: (repoPath: string | null) => Promise<Pick<Policy, "freeze">> }): FreezeSource => ({
  windows: async (repoPath) => (await policies.for(repoPath)).freeze,
});
