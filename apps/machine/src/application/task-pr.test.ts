import type { PrDetail } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { type TaskPrFacts, type TaskPrReader, taskPr } from "./task-pr.ts";

const detail = (over: Partial<PrDetail> = {}, facts: Record<string, unknown> = {}): PrDetail =>
  ({
    repo: "acme/app",
    number: 7,
    state: "open",
    facts: {
      url: "https://github.com/acme/app/pull/7",
      isDraft: false,
      headRef: "luna/14",
      baseRef: "main",
      reviewDecision: "APPROVED",
      mergeable: "MERGEABLE",
      checks: { state: "failure", passed: 3, total: 5, failed: [{ name: "unit", state: "FAILURE", url: null }, { name: "lint", state: "FAILURE", url: null }], all: [] },
      unresolvedThreads: 2,
      ...facts,
    },
    threads: [],
    reviews: [],
    files: [],
    ...over,
  }) as unknown as PrDetail;

const reader = (answer: PrDetail | Error, found: { number: number } | null = null): TaskPrReader & { asked: string[] } => {
  const asked: string[] = [];
  return {
    asked,
    detail: async (repo, number) => {
      asked.push(`${repo}#${number}`);
      if (answer instanceof Error) throw answer;
      return answer;
    },
    lookup: async () => (found ? { url: "u", number: found.number, isDraft: false } : null),
  };
};

const facts = (over: Partial<TaskPrFacts> = {}): TaskPrFacts => ({ task: { repo: "github.com/acme/app", branch: "luna/14", session: null }, events: [], ship: null, ...over });
const ship = { pr: { slug: "acme/app", number: 7, url: "u" }, autoMerge: { allowed: true, reason: "ok" }, fixRounds: 2 };

describe("a task's pull request", () => {
  it("is read from the ship watch's PR, with the words of the wire", async () => {
    const r = reader(detail());
    expect(await taskPr(r, facts({ ship }))).toEqual({
      pr: {
        repo: "acme/app",
        number: 7,
        url: "https://github.com/acme/app/pull/7",
        state: "open",
        draft: false,
        headRef: "luna/14",
        baseRef: "main",
        checks: { state: "failing", passed: 3, total: 5, failed: ["unit", "lint"] },
        reviewDecision: "approved",
        mergeable: "mergeable",
        unresolvedThreads: 2,
        autoMerge: true,
        fixRounds: 2,
      },
      problems: [],
    });
    expect(r.asked).toEqual(["acme/app#7"]);
  });

  it("still shows a merged PR, found from the one the machine opened", async () => {
    const r = reader(detail({ state: "merged" }, { reviewDecision: null, mergeable: "UNKNOWN", checks: { state: "success", passed: 5, total: 5, failed: [], all: [] } }));
    const answer = await taskPr(r, facts({ events: [{ kind: "stage.pr.opened", payload: { url: "u", number: 4 } }, { kind: "stage.pr.opened", payload: { url: "u", number: 7 } }] }));
    expect(answer.pr).toMatchObject({ number: 7, state: "merged", reviewDecision: "none", mergeable: "unknown", checks: { state: "passing", failed: [] }, autoMerge: null, fixRounds: null });
    expect(r.asked).toEqual(["acme/app#7"]);
  });

  it("takes the session's PR when there is no ship watch or opened PR", async () => {
    const r = reader(detail({ state: "closed" }));
    const session = { pr: { repo: "github.com/acme/app", number: 9, state: "closed" } } as unknown as TaskPrFacts["task"]["session"];
    expect((await taskPr(r, facts({ task: { repo: null, branch: null, session } }))).pr).toMatchObject({ state: "closed" });
    expect(r.asked).toEqual(["acme/app#9"]);
  });

  it("looks the branch's PR up when nothing else names one", async () => {
    const r = reader(detail(), { number: 7 });
    expect((await taskPr(r, facts())).pr?.number).toBe(7);
    expect(r.asked).toEqual(["acme/app#7"]);
  });

  it("is null, with no problem, for a task with no PR", async () => {
    expect(await taskPr(reader(detail()), facts())).toEqual({ pr: null, problems: [] });
    expect(await taskPr(reader(detail()), facts({ task: { repo: null, branch: null, session: null } }))).toEqual({ pr: null, problems: [] });
  });

  it("is null and a problem when GitHub cannot be read, or the machine has no connection to it", async () => {
    const failed = await taskPr(reader(new Error("rate limited")), facts({ ship }));
    expect(failed.pr).toBeNull();
    expect(failed.problems).toEqual([{ code: "pr_unreadable", message: "the pull request could not be read: rate limited" }]);
    const none = await taskPr(undefined, facts({ ship }));
    expect(none).toMatchObject({ pr: null, problems: [{ code: "pr_unreadable" }] });
  });
});
