// The settings areas (`GET|PATCH /settings/{area}`): a rev, the switch of the area's loops and automatic writes, and the area's own values. Postgres
// keeps them; the switches and the values are read at boot and kept here, so a loop asks `enabled` without a query.
import { type AreaSettings, SETTINGS_AREAS, type SettingsArea } from "@hardness/contracts";
import { z } from "zod";

/** An area as it is kept: `enabled` is null while nobody has decided it. */
export type StoredArea = Omit<AreaSettings, "enabled" | "decided"> & { enabled: boolean | null };

export interface SettingsStore {
  all(): Promise<StoredArea[]>;
  /** Decides the areas that nobody has: one that is not there is made, at rev 1, and one with values alone goes up by one. One that is decided stays as it is. */
  seed(areas: Array<{ area: SettingsArea; enabled: boolean }>): Promise<void>;
  /** Writes only when the area is still at `rev`, and answers it at the next one; null when it moved. An area that is not there yet is at rev 0. */
  write(area: SettingsArea, rev: number, next: { enabled: boolean | null; values: Record<string, unknown> }): Promise<StoredArea | null>;
}

/** What an area's values may hold. An area with none registered (B1 freezes the envelope only) takes an empty `values` and nothing else. */
export interface AreaValues {
  /** The values with a part of a PATCH laid over them; throws a ZodError on a part that does not fit. No value may be a host that a credential is sent to. */
  patch(current: Record<string, unknown>, part: unknown): Record<string, unknown>;
  /** What a GET shows for what is stored: the defaults filled in. */
  read?(stored: Record<string, unknown>): Record<string, unknown>;
  /** What a GET adds beside the values, read-only (`settings/machine`'s structural settings). */
  fixed?(): NonNullable<AreaSettings["fixed"]>;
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
  /** The values as they are stored, without the area's read over them (what an older machine kept that the schema drops). */
  raw?(): Promise<Record<string, unknown>>;
  /** The machine's own write, taken only when the area is still at `rev`; false when it moved. */
  write(values: Record<string, unknown>, rev: number): Promise<boolean>;
  onChange(listener: () => void): () => void;
}

const undecided = (area: SettingsArea): StoredArea => ({ area, rev: 0, enabled: null, values: {} });

export class Settings {
  private readonly areas = new Map<SettingsArea, StoredArea>();
  private readonly shapes = new Map<SettingsArea, AreaValues>();
  private readonly listeners = new Set<Listener>();

  constructor(private readonly store: SettingsStore) {}

  /** Reads every area. `decide` says what an area that is not there yet starts as: on or off, or null while it cannot be told, and then it is asked again
   *  at the next boot. An undecided area is off (at rev 0 while nothing was written to it); a PATCH of `enabled` decides it, and one of `values` does not. */
  async open(decide: (area: SettingsArea) => boolean | null): Promise<void> {
    const decided = SETTINGS_AREAS.flatMap((area) => {
      const enabled = decide(area);
      return enabled === null ? [] : [{ area, enabled }];
    });
    await this.store.seed(decided);
    for (const area of await this.store.all()) this.areas.set(area.area, area);
  }

  /** The areas that nobody has decided yet. */
  undecided(): SettingsArea[] {
    return SETTINGS_AREAS.filter((area) => (this.areas.get(area)?.enabled ?? null) === null);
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
    const kept = this.areas.get(area) ?? undecided(area);
    const stored: AreaSettings = { ...kept, enabled: kept.enabled ?? false, decided: kept.enabled !== null };
    const shape = this.shapes.get(area);
    const values = shape?.read ? shape.read(stored.values) : stored.values;
    return { ...stored, values, ...(shape?.fixed ? { fixed: shape.fixed() } : {}) };
  }

  async patch(area: SettingsArea, rev: number, part: { enabled?: boolean | undefined; values?: unknown }): Promise<AreaSettings> {
    const now = this.areas.get(area) ?? undecided(area);
    if (now.rev !== rev) throw new StaleRevError(this.get(area));
    const values = part.values === undefined ? now.values : (this.shapes.get(area) ?? NO_VALUES).patch(now.values, part.values);
    await this.put(area, rev, { enabled: part.enabled ?? now.enabled, values });
    return this.get(area);
  }

  port(area: SettingsArea): SettingsPort {
    return {
      read: async () => this.get(area),
      raw: async () => structuredClone(this.areas.get(area)?.values ?? {}),
      write: async (values, rev) => {
        try {
          await this.put(area, rev, { enabled: this.areas.get(area)?.enabled ?? null, values });
          return true;
        } catch (error) {
          if (error instanceof StaleRevError) return false;
          throw error;
        }
      },
      onChange: (listener) => this.onChange((change) => (change.area === area ? listener() : undefined)),
    };
  }

  private async put(area: SettingsArea, rev: number, next: { enabled: boolean | null; values: Record<string, unknown> }): Promise<void> {
    const before = this.areas.get(area);
    const written = await this.store.write(area, rev, next);
    if (!written) {
      for (const fresh of await this.store.all()) this.areas.set(fresh.area, fresh);
      throw new StaleRevError(this.get(area));
    }
    this.areas.set(area, written);
    for (const listener of this.listeners) {
      try {
        await listener({ area, rev: written.rev, enabledChanged: (before?.enabled ?? false) !== (written.enabled ?? false) });
      } catch (error) {
        console.error(`settings: a listener of ${area} failed`, error);
      }
    }
  }
}
