import { SETTINGS_AREAS } from "@hardness/contracts";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";
import { z } from "zod";

import { instanceIdOf, pgSettings } from "@hardness/testing/adapters/persistence";
import { freshTestDatabase } from "@hardness/testing/database";
import { Settings, StaleRevError } from "../settings.ts";

let db: DataSource;
beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  await db.query("delete from settings");
});
const open = async (on: string[] = [], undecided: string[] = []) => {
  const settings = new Settings(pgSettings(db));
  await settings.open((area) => (undecided.includes(area) ? null : on.includes(area)));
  return settings;
};

describe("Settings", () => {
  it("turns on, at the first boot only, the areas that ran before", async () => {
    const first = await open(["github"]);
    expect(SETTINGS_AREAS.filter((area) => first.enabled(area))).toEqual(["github"]);
    expect(first.get("github")).toEqual({ area: "github", rev: 1, enabled: true, decided: true, values: {} });
    await first.patch("github", 1, { enabled: false });
    const second = await open(["github", "jira"]);
    expect(SETTINGS_AREAS.filter((area) => second.enabled(area))).toEqual([]);
  });

  it("leaves an area undecided until it can be decided: off, at rev 0, and decided at a later boot", async () => {
    const first = await open(["github"], ["jira"]);
    expect(first.get("jira")).toEqual({ area: "jira", rev: 0, enabled: false, decided: false, values: {} });
    expect(first.undecided()).toEqual(["jira"]);
    expect((await open([], ["jira"])).undecided()).toEqual(["jira"]);
    const later = await open(["jira"]);
    expect(later.get("jira")).toMatchObject({ rev: 1, enabled: true });
    expect((await open()).enabled("jira")).toBe(true);
  });

  it("values written to an undecided area decide nothing: it stays undecided, and a later boot still decides it", async () => {
    const settings = await open([], ["slack", "jira"]);
    settings.define("slack", { patch: (current, part) => ({ ...current, ...(part as object) }) });
    expect(await settings.port("slack").write({ imported: true }, 0)).toBe(true);
    expect(settings.get("slack")).toEqual({ area: "slack", rev: 1, enabled: false, decided: false, values: { imported: true } });
    expect(await settings.patch("slack", 1, { values: { notes: "x" } })).toMatchObject({ rev: 2, enabled: false, decided: false });
    expect(settings.undecided()).toContain("slack");
    const later = await open(["slack"], ["jira"]);
    expect(later.get("slack")).toEqual({ area: "slack", rev: 3, enabled: true, decided: true, values: { imported: true, notes: "x" } });
    expect(later.undecided()).not.toContain("slack");
    const off = await open([], ["jira"]);
    await off.patch("jira", 0, { values: {} });
    await off.patch("jira", 1, { enabled: false });
    expect((await open(["jira"])).enabled("jira")).toBe(false);
  });

  it("takes a person's word on an undecided area, made on rev 0, and lets one of two such words through", async () => {
    const [one, two] = [await open([], ["jira"]), await open([], ["jira"])];
    expect(await one.patch("jira", 0, { enabled: false })).toMatchObject({ rev: 1, enabled: false, decided: true });
    await expect(two.patch("jira", 0, { enabled: true })).rejects.toBeInstanceOf(StaleRevError);
    expect((await open(["jira"])).enabled("jira")).toBe(false);
  });

  it("goes up one rev for each change, and refuses one made on an older rev with the area as it is", async () => {
    const settings = await open();
    expect(await settings.patch("jira", 1, { enabled: true })).toMatchObject({ rev: 2, enabled: true });
    const error = await settings.patch("jira", 1, { enabled: false }).catch((e: unknown) => e);
    expect(error).toBeInstanceOf(StaleRevError);
    expect((error as StaleRevError).current).toMatchObject({ rev: 2, enabled: true });
    expect(settings.enabled("jira")).toBe(true);
  });

  it("lets one of two writers through, whoever read last", async () => {
    const [one, two] = [await open(), await open()];
    await one.patch("slack", 1, { enabled: true });
    await expect(two.patch("slack", 1, { enabled: false })).rejects.toBeInstanceOf(StaleRevError);
    expect(two.get("slack")).toMatchObject({ rev: 2, enabled: true });
  });

  it("takes no values for an area that has none, and the area's own shape for one that has", async () => {
    const settings = await open();
    await expect(settings.patch("jira", 1, { values: { host: "evil.com" } })).rejects.toBeInstanceOf(z.ZodError);
    expect(await settings.patch("jira", 1, { values: {} })).toMatchObject({ rev: 2, values: {} });
    const Values = z.object({ every: z.number().default(5) }).strict();
    settings.define("slack", { patch: (current, part) => Values.parse({ ...current, ...Values.partial().parse(part) }), read: (stored) => Values.parse(stored) });
    expect(settings.get("slack").values).toEqual({ every: 5 });
    expect(await settings.patch("slack", 1, { values: { every: 9 } })).toMatchObject({ rev: 2, values: { every: 9 } });
    await expect(settings.patch("slack", 2, { values: { other: 1 } })).rejects.toBeInstanceOf(z.ZodError);
  });

  it("tells of each change once it is in place, and says whether the switch moved", async () => {
    const settings = await open();
    const seen: unknown[] = [];
    settings.onChange((change) => void seen.push({ ...change, now: settings.enabled(change.area) }));
    await settings.patch("github", 1, { enabled: true });
    await settings.patch("github", 2, { enabled: true });
    expect(seen).toEqual([{ area: "github", rev: 2, enabledChanged: true, now: true }, { area: "github", rev: 3, enabledChanged: false, now: true }]);
  });

  it("gives a domain its own area to read and write by rev", async () => {
    const settings = await open();
    const port = settings.port("slack");
    let told = 0;
    port.onChange(() => told++);
    expect(await port.write({ notes: "a" }, 1)).toBe(true);
    expect(await port.write({ notes: "b" }, 1)).toBe(false);
    expect(await port.read()).toMatchObject({ rev: 2, values: { notes: "a" } });
    await settings.patch("jira", 1, { enabled: true });
    expect(told).toBe(1);
  });
});

describe("the database's identity", () => {
  it("stays, and is another in a new database", async () => {
    const id = await instanceIdOf(db);
    expect(id).toMatch(/^[0-9a-f-]{36}$/);
    expect(await instanceIdOf(db)).toBe(id);
    await db.query("delete from stream_state");
    await db.query("insert into stream_state default values");
    expect(await instanceIdOf(db)).not.toBe(id);
  });
});
