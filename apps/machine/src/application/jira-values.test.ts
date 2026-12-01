import type { AreaSettings } from "./jira-values.ts";
import { ZodError } from "zod";
import { describe, expect, it } from "vitest";

import { mappedJira } from "../domain/jira-mapping.ts";
import { jiraValues, mergeJiraValues } from "./jira-values.ts";

const APP = "github.com/acme/app";
const OPS = "github.com/acme/ops";
const two = () => ({
  repos: {
    [APP]: { site: "acme.atlassian.net", project: "PLAT", intake: { jql: "project = PLAT", everyMinutes: 5 }, on: { implementing: "In Progress", closed: "Done" }, fields: { closed: { customfield_1: "{pr_url}", customfield_2: "{branch}" } }, comments: "gates", branch: "{type}/{key}" },
    [OPS]: { site: "beta.atlassian.net", project: "OPS" },
  },
  incidents: { site: "beta.atlassian.net" },
  actionItems: { site: "acme.atlassian.net", project: "PLAT" },
});

describe("a patch of settings/jira", () => {
  it("removes one repository of two with null, and leaves the other as it is", () => {
    const { [OPS]: _gone, ...rest } = two().repos;
    expect(mergeJiraValues(two(), { repos: { [OPS]: null } })).toEqual({ ...two(), repos: rest });
    // Again, and one that was never there: nothing.
    expect(mergeJiraValues(mergeJiraValues(two(), { repos: { [OPS]: null } }), { repos: { [OPS]: null, "github.com/acme/never": null } }).repos).toEqual(rest);
  });

  it("removes a nested member with null: an intake, a state, a field, a name", () => {
    const app = (patch: unknown) => mergeJiraValues(two(), { repos: { [APP]: patch } }).repos[APP]!;
    expect(app({ intake: null })).not.toHaveProperty("intake");
    expect(app({ intake: { everyMinutes: null } }).intake).toEqual({ jql: "project = PLAT" });
    expect(app({ on: { closed: null } }).on).toEqual({ implementing: "In Progress" });
    expect(app({ fields: { closed: { customfield_1: null } } }).fields).toEqual({ closed: { customfield_2: "{branch}" } });
    expect(app({ fields: { closed: null } }).fields).toEqual({});
    expect(app({ comments: null, branch: null })).not.toHaveProperty("branch");
    expect(mergeJiraValues(two(), { actionItems: { project: null }, incidents: null })).toMatchObject({ actionItems: { site: "acme.atlassian.net" }, incidents: {} });
    expect(mergeJiraValues(two(), { repos: null }).repos).toEqual({});
  });

  it("leaves an object that {} names, and every key it does not name", () => {
    for (const patch of [{}, { repos: {} }, { repos: { [APP]: {} } }, { repos: { [APP]: { on: {}, fields: { closed: {} }, intake: {} } } }, { incidents: {} }]) expect(mergeJiraValues(two(), patch)).toEqual(two());
    expect(mergeJiraValues(two(), { repos: { [APP]: { on: { awaiting_ship: "In Review" } } } }).repos[APP]!.on).toEqual({ implementing: "In Progress", closed: "Done", awaiting_ship: "In Review" });
  });

  it("is unaffected by a client that sends the whole map", () => {
    expect(mergeJiraValues(two(), two())).toEqual(two());
    expect(mergeJiraValues(two(), jiraValues.read({ ...two() }))).toEqual(two());
    const changed = two();
    changed.repos[OPS] = { ...changed.repos[OPS], project: "OPSX" };
    expect(mergeJiraValues(two(), changed)).toEqual(changed);
    // From nothing as well.
    expect(mergeJiraValues({}, two())).toEqual(two());
  });

  it("keeps the empty string as off, which is another thing than null", () => {
    const yaml = { project: "PLAT", intake: { jql: "project = PLAT AND labels = luna", everySecs: 300 }, on: { closed: "Shipped" }, comments: "milestones" as const, fields: { closed: { customfield_9: "x" } }, branch: "{key}" };
    const inForce = (patch: unknown) => mappedJira(yaml, mergeJiraValues(two(), { repos: { [APP]: patch } }).repos[APP]!)!;
    expect(inForce({ on: { closed: "" } }).on).toEqual({ implementing: "In Progress" });
    expect(inForce({ on: { closed: null } }).on).toEqual({ implementing: "In Progress", closed: "Shipped" });
    expect(inForce({ intake: { jql: "" } }).intake).toBeNull();
    expect(inForce({ intake: null }).intake).toEqual(yaml.intake);
    // A state's last field taken away leaves an empty record, which sets none; the state taken away is luna.yaml's again.
    expect(inForce({ fields: { closed: { customfield_1: null, customfield_2: null } } }).fields).toEqual({});
    expect(inForce({ fields: { closed: null } }).fields).toEqual(yaml.fields);
  });

  it("is validated once merged: a repository needs its site and project, whole or in parts, and a refused patch changes nothing", () => {
    const old = two();
    expect(mergeJiraValues({}, { repos: { [APP]: { site: "https://ACME.atlassian.net/", project: "PLAT" } } }).repos[APP]).toEqual({ site: "acme.atlassian.net", project: "PLAT" });
    expect(mergeJiraValues(old, { repos: { [APP]: { project: "NEW" } } }).repos[APP]).toMatchObject({ site: "acme.atlassian.net", project: "NEW" });
    for (const bad of [
      { repos: { "github.com/acme/new": { project: "NEW" } } },
      { repos: { [APP]: { site: null } } },
      { repos: { [APP]: { project: null } } },
      { repos: { [APP]: { intake: { jql: null } } } },
      { repos: { [APP]: { on: { nowhere: "x" } } } },
      { repos: { [APP]: "PLAT" } },
      { repos: { [APP]: { token: "x" } } },
      { repos: { [APP]: { fields: { closed: { "bad id": "x" } } } } },
      { repos: { "gitlab.com/a/b": { site: "a.b", project: "PP" } } },
      { repos: [] },
      { nope: 1 },
      JSON.parse('{"__proto__":{"x":1}}'),
      null,
      "x",
      [],
    ])
      expect(() => mergeJiraValues(old, bad), JSON.stringify(bad)).toThrow(ZodError);
    expect(old).toEqual(two());
    // A name that is no field's is not kept, and reaches no prototype.
    const kept = mergeJiraValues(two(), { repos: { [APP]: { fields: { closed: JSON.parse('{"__proto__":"x"}') } } } });
    expect(kept).toEqual(two());
    expect(Object.keys(kept.repos[APP]!.fields!.closed!)).toEqual(["customfield_1", "customfield_2"]);
  });

  it("takes a repository's name in any case for the one that is stored, and refuses a patch that names one twice", () => {
    expect(mergeJiraValues(two(), { repos: { "github.com/ACME/Ops": null } }).repos).not.toHaveProperty(OPS);
    expect(mergeJiraValues(two(), { repos: { "github.com/ACME/Ops": { project: "OPSX" } } }).repos[OPS]).toEqual({ site: "beta.atlassian.net", project: "OPSX" });
    expect(Object.keys(mergeJiraValues(two(), { repos: { "github.com/ACME/Ops": { project: "OPSX" } } }).repos)).toEqual([APP, OPS]);
    expect(() => mergeJiraValues(two(), { repos: { [OPS]: null, "github.com/acme/OPS": { project: "X1" } } })).toThrow(ZodError);
    expect(() => mergeJiraValues({}, { repos: { [OPS]: two().repos[OPS], "github.com/acme/OPS": two().repos[OPS] } })).toThrow(ZodError);
  });

  it("reads what is stored with its defaults, and a value that does not fit any more without the rest", () => {
    expect(jiraValues.read({})).toEqual({ repos: {}, incidents: {}, actionItems: {} });
    expect(jiraValues.read(two())).toEqual(two());
    expect(jiraValues.read({ repos: { [APP]: { site: 1 }, [OPS]: two().repos[OPS] }, incidents: { site: 1 }, old: true })).toEqual({ repos: { [OPS]: two().repos[OPS] }, incidents: {}, actionItems: {} });
  });
});

/** `Settings` of the foundation, as much of it as a patch goes through: taken only on the rev it was made on. */
function settings(values: Record<string, unknown> = {}) {
  let stored: AreaSettings = { rev: 1, values };
  const write = async (rev: number, next: Record<string, unknown>): Promise<AreaSettings | null> => (await Promise.resolve(), stored.rev === rev ? (stored = { rev: rev + 1, values: next }) : null);
  return {
    get: () => ({ rev: stored.rev, values: jiraValues.read(stored.values) }),
    patch: async (rev: number, part: unknown) => {
      if (rev !== stored.rev) return "stale_rev" as const;
      return (await write(rev, jiraValues.patch(stored.values, part))) ?? ("stale_rev" as const);
    },
  };
}

describe("patches made at once", () => {
  it("are taken one per rev: the one that lost is told, and made again on the new rev keeps both", async () => {
    const s = settings(two());
    const add = { repos: { "github.com/acme/new": { site: "acme.atlassian.net", project: "NEW" } } };
    const drop = { repos: { [OPS]: null } };
    const both = await Promise.all([s.patch(1, add), s.patch(1, drop)]);
    expect(both.filter((answer) => answer === "stale_rev")).toHaveLength(1);
    expect(s.get().rev).toBe(2);
    const lost = both[0] === "stale_rev" ? add : drop;
    expect(await s.patch(1, lost)).toBe("stale_rev");
    expect(await s.patch(s.get().rev, lost)).toMatchObject({ rev: 3 });
    expect(Object.keys(s.get().values.repos).sort()).toEqual([APP, "github.com/acme/new"].sort());
  });

  it("do not undo each other when each names only its own repository, as a whole map sent on an old rev is refused", async () => {
    const s = settings(two());
    const old = s.get();
    await s.patch(1, { repos: { [APP]: { project: "PLATX" } } });
    expect(await s.patch(old.rev, old.values)).toBe("stale_rev");
    expect(await s.patch(2, { repos: { [OPS]: { project: "OPSX" } } })).toMatchObject({ rev: 3 });
    expect([s.get().values.repos[APP]!.project, s.get().values.repos[OPS]!.project]).toEqual(["PLATX", "OPSX"]);
  });
});
