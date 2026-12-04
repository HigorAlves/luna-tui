import type { AreaSettings } from "../jira-values.ts";
import { ZodError } from "zod";
import { describe, expect, it } from "vitest";

import { jiraValues, mergeJiraValues } from "../jira-values.ts";

const both = () => ({ incidents: { site: "beta.atlassian.net" }, actionItems: { site: "acme.atlassian.net", project: "PLAT" } });

describe("a patch of settings/jira", () => {
  it("removes a member with null, leaves what {} names and every key it does not name", () => {
    expect(mergeJiraValues(both(), { actionItems: { project: null }, incidents: null })).toEqual({ repos: {}, actionItems: { site: "acme.atlassian.net" }, incidents: {} });
    for (const patch of [{}, { incidents: {} }, { actionItems: {} }]) expect(mergeJiraValues(both(), patch)).toEqual({ repos: {}, ...both() });
    expect(mergeJiraValues(both(), both())).toEqual({ repos: {}, ...both() });
    expect(mergeJiraValues({}, both())).toEqual({ repos: {}, ...both() });
  });

  it("takes no repository's mapping: a repository's Jira is its project's settings, and what has not moved stays", () => {
    expect(() => mergeJiraValues(both(), { repos: { "github.com/acme/app": { site: "acme.atlassian.net", project: "OPS" } } })).toThrow(ZodError);
    const repos = { "github.com/acme/app": { site: "acme.atlassian.net", project: "OPS" } };
    expect(mergeJiraValues({ ...both(), repos }, {})).toEqual({ ...both(), repos });
  });

  it("is validated once merged, and a refused patch changes nothing", () => {
    expect(() => mergeJiraValues(both(), { incidents: { site: "http://acme.atlassian.net" } })).toThrow(ZodError);
    expect(() => mergeJiraValues(both(), { actionItems: { project: "ops" } })).toThrow(ZodError);
    expect(() => mergeJiraValues(both(), { nope: true })).toThrow(ZodError);
  });

  it("reads what is stored with its defaults, and a value that does not fit any more without the rest", () => {
    expect(jiraValues.read({})).toEqual({ repos: {}, incidents: {}, actionItems: {} });
    expect(jiraValues.read(both())).toEqual({ repos: {}, ...both() });
    expect(jiraValues.read({ repos: { x: 1 }, incidents: { site: 1 }, actionItems: both().actionItems, old: true })).toEqual({ repos: {}, incidents: {}, actionItems: both().actionItems });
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
    const s = settings(both());
    const one = { incidents: { site: "acme.atlassian.net" } };
    const two = { actionItems: { project: "OPS" } };
    const answers = await Promise.all([s.patch(1, one), s.patch(1, two)]);
    expect(answers.filter((answer) => answer === "stale_rev")).toHaveLength(1);
    const lost = answers[0] === "stale_rev" ? one : two;
    expect(await s.patch(s.get().rev, lost)).toMatchObject({ rev: 3 });
    expect(s.get().values).toEqual({ repos: {}, incidents: { site: "acme.atlassian.net" }, actionItems: { site: "acme.atlassian.net", project: "OPS" } });
  });
});
