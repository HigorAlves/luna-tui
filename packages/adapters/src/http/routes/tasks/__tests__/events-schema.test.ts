import { describe, expect, it } from "vitest";

import { StreamMessageSchema } from "../events.openapi.ts";

describe("the event stream's messages", () => {
  // stage.started and task.closed only told a terminal board to open and close a log tab; no client reads them.
  it("has run.started for a stage's run, and no stage.started or task.closed", () => {
    const run = { type: "run.started", taskId: "t", runId: "r", stage: "triage", attempt: 1, engine: null, startedAt: "t" };
    expect(StreamMessageSchema.safeParse(run).success).toBe(true);
    expect(StreamMessageSchema.safeParse({ type: "stage.started", taskId: "t", label: "l", cwd: "/w", container: "c" }).success).toBe(false);
    expect(StreamMessageSchema.safeParse({ type: "task.closed", id: "t" }).success).toBe(false);
  });
});
