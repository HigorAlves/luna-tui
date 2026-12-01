// The `slack` settings area as the machine reads it, and the one import of what was configured before it: the hand-edited slack-triage.md,
// its learned lines and the environment's sends. The file is read once and never written.
import { DEFAULT_SLACK_SETTINGS, SlackSettings } from "@hardness/contracts";

import { learnedPath, parseRules } from "../domain/slack-rules.ts";
import { settingsOfRules } from "../domain/slack-settings-rules.ts";
import { messageOf } from "./slack.ts";
import type { SlackWorkspaceStore } from "./slack-workspaces.ts";

/** The settings store's `slack` area (the foundation's `GET|PATCH /settings/slack` writes the same one). */
export interface SlackSettingsPort {
  read(): Promise<{ rev: number; enabled: boolean; values: unknown }>;
  /** The machine's own write, taken only when the area is still at `rev`; false when it moved. */
  write(values: SlackSettings, rev: number): Promise<boolean>;
  onChange(listener: () => void): () => void;
}

/** What was configured before there were settings: the rules file and the environment. */
export interface LegacySlackConfig {
  rulesPath: string;
  markRead?: boolean;
  scope?: "opted_in" | "all";
  intervalSeconds?: number;
  digestAt?: { hour: number; minute: number } | null;
  statusChannel?: string | null;
  incidentChannel?: string | null;
  botChannel?: string | null;
}

export interface SlackSettingsOptions {
  port: SlackSettingsPort;
  workspaces: Pick<SlackWorkspaceStore, "importLearned">;
  files: { read(path: string): Promise<string | null> };
  legacy?: LegacySlackConfig;
  now?: () => Date;
}

const WRITE_TRIES = 5;

export class SlackSettingsReader {
  private on = false;
  /** The stored values fitted at least once. */
  private read = false;
  private values: SlackSettings = SlackSettings.parse({});
  private readonly listeners = new Set<() => void>();

  constructor(private readonly options: SlackSettingsOptions) {
    options.port.onChange(() => void this.refresh());
  }

  /** The area's switch. False until the area was read once, and while the old rules were not: a loop on default rules would store what a person muted. */
  get enabled(): boolean {
    return this.on && this.read && !this.importPending;
  }

  /** The old rules were not read yet (the file could not be). */
  get importPending(): boolean {
    return this.options.legacy !== undefined && this.values.imported === null;
  }

  current(): SlackSettings {
    return this.values;
  }

  /** Called after each change of the values or the switch. */
  onChange(listener: () => void): () => void {
    this.listeners.add(listener);
    return () => this.listeners.delete(listener);
  }

  /** Reads the area again. One that cannot be read, or does not fit, leaves what was read before. */
  async refresh(): Promise<void> {
    try {
      const area = await this.options.port.read();
      this.on = area.enabled;
      const parsed = SlackSettings.safeParse(area.values ?? {});
      if (parsed.success) {
        this.values = parsed.data;
        this.read = true;
      } else console.warn(`slack settings: not used, ${parsed.error.issues.map((i) => i.path.join(".")).join(", ")} does not fit`);
    } catch (error) {
      console.warn(`slack settings: could not be read: ${messageOf(error)}`);
      return;
    }
    for (const listener of this.listeners) listener();
  }

  /** Reads the old rules file into the settings, the first time only. A value a person already set stays. */
  async importOnce(): Promise<void> {
    await this.refresh();
    const { legacy, files } = this.options;
    if (!legacy || this.values.imported) return;
    const text = await files.read(legacy.rulesPath);
    const now = (this.options.now ?? (() => new Date()))().toISOString();
    await this.change((values) => {
      if (values.imported) return null;
      const part = {
        ...(text === null ? {} : settingsOfRules(parseRules(text))),
        ...(legacy.markRead === undefined ? {} : { markRead: legacy.markRead }),
        ...(legacy.scope === undefined ? {} : { scope: legacy.scope }),
        ...(legacy.intervalSeconds === undefined ? {} : { intervalSeconds: Math.min(3600, Math.max(10, legacy.intervalSeconds)) }),
      };
      // A value a person already changed is theirs: only one still at its default takes the file's.
      const untouched = Object.entries(part).filter(([key]) => JSON.stringify(values[key as keyof SlackSettings]) === JSON.stringify(DEFAULT_SLACK_SETTINGS[key as keyof SlackSettings]));
      const merged = Object.fromEntries(untouched.map(([key, value]) => [key, key === "replyClocks" ? { ...values.replyClocks, ...(value as object) } : value]));
      return SlackSettings.parse({ ...values, ...merged, imported: { at: now, found: text !== null, workspace: null } });
    });
    if (text !== null) console.log(`slack settings: the rules of ${legacy.rulesPath} are settings now; the file is not read again`);
  }

  /** The workspace that was configured said who it is: it takes the learned lines and the sends of the environment, once. */
  async importFor(workspace: string): Promise<void> {
    const { legacy, files, workspaces } = this.options;
    if (!legacy || !this.values.imported || this.values.imported.workspace !== null) return;
    const rules = await files.read(legacy.rulesPath);
    const learned = parseRules(rules ?? "", await files.read(learnedPath(legacy.rulesPath))).learned;
    await workspaces.importLearned(workspace, learned);
    const digest = legacy.digestAt ? { workspace, channel: null, at: `${String(legacy.digestAt.hour).padStart(2, "0")}:${String(legacy.digestAt.minute).padStart(2, "0")}` } : null;
    const at = (channel: string | null | undefined) => (channel ? { workspace, channel } : null);
    await this.change((values) =>
      values.imported?.workspace === null
        ? SlackSettings.parse({ ...values, digest: values.digest ?? digest, statusReport: values.statusReport ?? at(legacy.statusChannel), incidents: values.incidents ?? at(legacy.incidentChannel), bot: values.bot ?? at(legacy.botChannel), imported: { ...values.imported, workspace } })
        : null,
    );
  }

  /** The machine's own write: made on the area as it is now, tried again when a person changed it meanwhile. `change` answers null for "nothing to do". */
  private async change(change: (values: SlackSettings) => SlackSettings | null): Promise<void> {
    for (let i = 0; i < WRITE_TRIES; i++) {
      const area = await this.options.port.read();
      const next = change(SlackSettings.parse(area.values ?? {}));
      if (next === null || (await this.options.port.write(next, area.rev))) {
        await this.refresh();
        return;
      }
    }
    throw new Error("slack settings: they kept changing, so they were not written");
  }
}
