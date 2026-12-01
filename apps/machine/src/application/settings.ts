// The settings areas (`GET|PATCH /settings/{area}`): a rev, the switch of the area's loops and automatic writes, and the area's own values. Postgres
// keeps them; the switches and the values are read at boot and kept here, so a loop asks `enabled` without a query.
import { type AreaSettings, SETTINGS_AREAS, type SettingsArea } from "@hardness/contracts";
import { z } from "zod";

export interface SettingsStore {
  all(): Promise<AreaSettings[]>;
  /** Makes the areas that are not there yet, at rev 1; one that is there stays as it is. */
  seed(areas: Array<{ area: SettingsArea; enabled: boolean }>): Promise<void>;
  /** Writes only when the area is still at `rev`, and answers it at the next one; null when it moved. */
  write(area: SettingsArea, rev: number, next: { enabled: boolean; values: Record<string, unknown> }): Promise<AreaSettings | null>;
}

/** What an area's values may hold. An area with none registered (B1 freezes the envelope only) takes an empty `values` and nothing else. */
export interface AreaValues {
  /** The values with a part of a PATCH laid over them; throws a ZodError on a part that does not fit. No value may be a host that a credential is sent to. */
  patch(current: Record<string, unknown>, part: unknown): Record<string, unknown>;
  /** What a GET shows for what is stored: the defaults filled in. */
  read?(stored: Record<string, unknown>): Record<string, unknown>;
}
const NO_VALUES: AreaValues = { patch: (current, part) => ({ ...current, ...z.object({}).strict().parse(part) }) };

/** 409 `stale_rev`, with the area as it is now. */
export class StaleRevError extends Error {
  constructor(readonly current: AreaSettings) {
    super(`the ${current.area} settings changed since you read them; they are at rev ${current.rev} now`);
  }
}

export interface SettingsChange {
  area: SettingsArea;
  rev: number;
  enabledChanged: boolean;
}
type Listener = (change: SettingsChange) => void | Promise<void>;

/** One area as its domain reads and writes it, without going through HTTP. */
export interface SettingsPort {
  read(): Promise<{ rev: number; enabled: boolean; values: unknown }>;
  /** The machine's own write, taken only when the area is still at `rev`; false when it moved. */
  write(values: Record<string, unknown>, rev: number): Promise<boolean>;
  onChange(listener: () => void): () => void;
}

export class Settings {
  private readonly areas = new Map<SettingsArea, AreaSettings>();
  private readonly shapes = new Map<SettingsArea, AreaValues>();
  private readonly listeners = new Set<Listener>();

  constructor(private readonly store: SettingsStore) {}

  /** Reads every area. `enabled` says which areas a first boot turns on: those whose loops ran before there were settings. */
  async open(enabled: (area: SettingsArea) => boolean): Promise<void> {
    await this.store.seed(SETTINGS_AREAS.map((area) => ({ area, enabled: enabled(area) })));
    for (const area of await this.store.all()) this.areas.set(area.area, area);
  }

  /** Said once by the area's own factory, before the API serves. */
  define(area: SettingsArea, values: AreaValues): void {
    this.shapes.set(area, values);
  }

  /** Called after each change, with the area already changed. The PATCH answers once every listener is done. */
  onChange(listener: Listener): () => void {
    this.listeners.add(listener);
    return () => this.listeners.delete(listener);
  }

  enabled(area: SettingsArea): boolean {
    return this.areas.get(area)?.enabled ?? false;
  }

  get(area: SettingsArea): AreaSettings {
    const stored = this.areas.get(area) ?? { area, rev: 1, enabled: false, values: {} };
    const read = this.shapes.get(area)?.read;
    return read ? { ...stored, values: read(stored.values) } : stored;
  }

  async patch(area: SettingsArea, rev: number, part: { enabled?: boolean | undefined; values?: unknown }): Promise<AreaSettings> {
    const now = this.areas.get(area);
    if (!now || now.rev !== rev) throw new StaleRevError(this.get(area));
    const values = part.values === undefined ? now.values : (this.shapes.get(area) ?? NO_VALUES).patch(now.values, part.values);
    await this.put(area, rev, { enabled: part.enabled ?? now.enabled, values });
    return this.get(area);
  }

  port(area: SettingsArea): SettingsPort {
    return {
      read: async () => this.get(area),
      write: async (values, rev) => {
        try {
          await this.put(area, rev, { enabled: this.enabled(area), values });
          return true;
        } catch (error) {
          if (error instanceof StaleRevError) return false;
          throw error;
        }
      },
      onChange: (listener) => this.onChange((change) => (change.area === area ? listener() : undefined)),
    };
  }

  private async put(area: SettingsArea, rev: number, next: { enabled: boolean; values: Record<string, unknown> }): Promise<void> {
    const before = this.areas.get(area);
    const written = await this.store.write(area, rev, next);
    if (!written) {
      for (const fresh of await this.store.all()) this.areas.set(fresh.area, fresh);
      throw new StaleRevError(this.get(area));
    }
    this.areas.set(area, written);
    for (const listener of this.listeners) {
      try {
        await listener({ area, rev: written.rev, enabledChanged: before?.enabled !== written.enabled });
      } catch (error) {
        console.error(`settings: a listener of ${area} failed`, error);
      }
    }
  }
}
