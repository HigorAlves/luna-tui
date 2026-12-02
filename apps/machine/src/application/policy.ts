// The single reader of a repository's policy. Its settings live in the machine's database (`ProjectSettings`): the repo's luna.yaml is imported
// once, the first time the machine sees the repository, and never read again. The policy is kept per repository and rev, so a change through the
// API takes effect at the next stage with no restart. Values that stop validating (a schema that moved on) run on the defaults, said once per rev.
import { CONFIG_FILE, policyOf, validateLunaConfig } from "../domain/luna-config.ts";
import type { MachinePolicy } from "@hardness/contracts";

import { boundSandbox } from "../domain/sandbox-bounds.ts";
import { DEFAULT_POLICY, type Policy } from "../domain/policy.ts";
import { ProjectSettings } from "./project-settings.ts";

export { CONFIG_FILE };

export interface PolicyStoreOptions {
  warn?: (message: string) => void;
  /** The owner's sandbox policy: every policy this store hands out has its `factory.sandbox` held within it. Absent, a repo's values stand. */
  machinePolicy?: MachinePolicy;
  /** Where the repositories' settings are; absent, a store of its own in memory (tests, tools). */
  settings?: ProjectSettings;
}

const fresh = (): Policy => ({ ...DEFAULT_POLICY, qaTargets: [], services: {}, toolchains: {}, sla: {}, engines: {}, engineBudgets: {}, decisions: {}, freeze: [] });

export class PolicyStore {
  private readonly cache = new Map<string, { rev: number; policy: Policy }>();
  private readonly warn: (message: string) => void;
  private readonly machinePolicy: MachinePolicy | null;
  readonly settings: ProjectSettings;

  constructor(options: PolicyStoreOptions = {}) {
    this.warn = options.warn ?? ((message) => console.warn(message));
    this.machinePolicy = options.machinePolicy ?? null;
    this.settings = options.settings ?? new ProjectSettings({ warn: this.warn });
    this.settings.onChange((key) => this.cache.delete(key));
  }

  /** The repo's policy right now, its sandbox held within the machine's policy; the defaults for a repo without settings, or for no repo. */
  async for(repoPath: string | null): Promise<Policy> {
    const policy = await this.read(repoPath);
    if (!this.machinePolicy) return policy;
    const { sandbox, bounds } = boundSandbox(policy.factory.sandbox, this.machinePolicy);
    return { ...policy, factory: { ...policy.factory, sandbox }, bounds };
  }

  private async read(repoPath: string | null): Promise<Policy> {
    if (!repoPath) return fresh();
    const { key, row } = await this.settings.forCheckout(repoPath);
    if (!row) return fresh();
    const cached = this.cache.get(key);
    if (cached?.rev === row.rev) return { ...cached.policy };
    let policy: Policy;
    try {
      const said = new Set<string>();
      const warn = (message: string) => void (said.has(message) || (said.add(message), this.warn(`${key} settings: ${message}`)));
      policy = policyOf(validateLunaConfig(row.values, warn), warn);
    } catch (error) {
      this.warn(`${key} settings (rev ${row.rev}): ${error instanceof Error ? error.message : String(error)}; running on the defaults until they are fixed in Luna`);
      policy = fresh();
    }
    this.cache.set(key, { rev: row.rev, policy });
    return { ...policy };
  }
}
