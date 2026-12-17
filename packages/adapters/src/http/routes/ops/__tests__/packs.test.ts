import { TestPipeline } from "@hardness/testing/pipeline";
import { PACKS, PackId } from "@hardness/contracts";
import { describe, expect, it } from "vitest";
import { previewOn } from "@hardness/testing/policies";

import { Pipeline } from "@hardness/application/pipeline";
import { StubStages } from "@hardness/application/pipeline";
import { createApp } from "../../../app.ts";
import { Bus } from "../../../bus.ts";

// No test here reads a table: the data source is never used.
const db = {} as never;

describe("GET /packs", () => {
  it("lists every pack in the registry with the states it runs in", async () => {
    const pipeline = new TestPipeline(db, new StubStages().runnerFor, { inline: true, policies: previewOn, hasConfig: () => true });
    const response = await createApp({ db, pipeline, bus: new Bus() }).request("/packs");
    expect(response.status).toBe(200);
    const packs = (await response.json()) as Array<Record<string, unknown>>;
    expect(packs.map((p) => p.id)).toEqual(PackId.options);
    expect(packs.find((p) => p.id === "implementing")).toEqual({
      id: "implementing",
      agent: "implementer",
      kind: "agent",
      engines: PACKS.implementing.engines,
      effort: PACKS.implementing.effort,
      writable: true,
      maxTurns: PACKS.implementing.maxTurns,
      timeoutMs: PACKS.implementing.timeoutMs,
      states: ["implementing"],
    });
  });
});
