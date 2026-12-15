// The gate_resolve decision answers a stop the machine may answer: a retry, one command granted for one run, a new plan, or a person.
import { TestPipeline } from "@hardness/testing/pipeline";
import type { TaskState } from "@hardness/contracts";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import type { Policy } from "@hardness/domain/projects";
import { freshTestDatabase } from "@hardness/testing/database";
import { PREVIEW_ON } from "@hardness/testing/policies";
import type { Pipeline } from "../pipeline.ts";
import type { StageContext, StageResult } from "@application/shared/ports.ts";
import type { Decide } from "@application/verify/stages/check-decide.ts";
import { StubStages } from "../stages/stubs.ts";

let db: DataSource;
const stubs = new StubStages();
const MIN = 60_000;

beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  await db.query("truncate tasks cascade");
  stubs.reset();
});

const DENIED = { escalation: "other", reason: "The Bash tool allows no `bash` command, and the call to run `bash scripts/db/refresh-db.test.sh` was denied." };
const answer = (action: string, command = "bash") => ({ action: { choice: action, confidence: 0.95 }, command: { choice: command, confidence: 0.95 } });

function make(decided: Record<string, unknown> | null, autoResolve: Policy["autoResolve"] = "safe") {
  const contexts: StageContext[] = [];
  const asked: string[] = [];
  const decide: Decide = async (pack) => (asked.push(pack), decided ?? {});
  const policy: Policy = { ...PREVIEW_ON, autoResolve, factory: { ...PREVIEW_ON.factory, gates: { escalated: { auto_after_minutes: 5, auto_max: 2, auto_card_max: 10 } } } };
  const implementing = async (context: StageContext): Promise<StageResult> => (contexts.push(context), { outcome: "escalated", detail: DENIED });
  const p = new TestPipeline(db, (stage: TaskState) => (stage === "implementing" ? implementing : stubs.runnerFor(stage)), {
    inline: true,
    policies: { for: async () => policy },
    hasConfig: () => true,
    escalationDecide: { decide: decided === null ? null : decide },
  });
  return { p, contexts, asked };
}

async function stopped(p: Pipeline) {
  const task = await p.createTask({ title: "Mirror Production to Demo" });
  await p.start(task.id);
  await p.decide(task.id, "approved");
  return task.id;
}
const openGate = async (p: Pipeline, id: string) => (await p.approvals(id)).find((a) => a.kind === "escalated" && a.decision === null)!;
const due = async (p: Pipeline, id: string) => p.answerEscalations(new Date((await openGate(p, id)).createdAt.getTime() + 6 * MIN));

describe("gate_resolve at a stop", () => {
  it("grants the denied command for the next run only, and logs what it did", async () => {
    const { p, contexts, asked } = make(answer("grant"));
    const id = await stopped(p);
    expect(await due(p, id)).toBe(1);
    expect(asked).toContain("gate_resolve");
    expect(contexts).toHaveLength(2);
    expect(contexts[1]!.grantedCommands).toEqual(["bash"]);
    const resolved = (await p.events(id)).find((e) => e.kind === "gate.resolved")!;
    expect(resolved.payload).toMatchObject({ action: "grant", commands: ["bash"] });
  });

  it("asks a person when the same stop comes back after a resolution: never a third identical try", async () => {
    const { p, contexts } = make(answer("grant"));
    const id = await stopped(p);
    await due(p, id);
    expect(await due(p, id)).toBe(0);
    expect(contexts).toHaveLength(2);
    expect((await p.get(id)).state).toBe("escalated");
    const gate = await openGate(p, id);
    expect(gate.requested).toMatchObject({ auto: null, resolve: { action: "person", why: expect.stringContaining("came back") } });
    expect(gate.requested.autoOff).toContain("came back");
  });

  it("asks a person when the decision names a command it never grants", async () => {
    const { p, contexts } = make(answer("grant", "git push"));
    const id = await stopped(p);
    expect(await due(p, id)).toBe(0);
    expect(contexts).toHaveLength(1);
    expect((await openGate(p, id)).requested).toMatchObject({ resolve: { action: "person" } });
  });

  it("sends the card back to Plan only in wide mode", async () => {
    const safe = make(answer("replan"));
    const one = await stopped(safe.p);
    expect(await due(safe.p, one)).toBe(0);
    expect((await safe.p.get(one)).state).toBe("escalated");

    const wide = make(answer("replan"), "wide");
    const two = await stopped(wide.p);
    expect(await due(wide.p, two)).toBe(1);
    expect((await wide.p.approvals(two)).find((a) => a.kind === "escalated")).toMatchObject({ decision: "sent_back", response: { by: "machine", resolve: { action: "replan" } } });
  });

  it("keeps today's answer when it is off or no decision can run", async () => {
    for (const { p, asked } of [make(answer("grant"), "off"), make(null)]) {
      const id = await stopped(p);
      expect(await due(p, id)).toBe(1);
      expect(asked).not.toContain("gate_resolve");
    }
  });
});
