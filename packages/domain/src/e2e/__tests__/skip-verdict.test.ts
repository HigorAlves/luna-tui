import { describe, expect, it } from "vitest";

import { skipAccepted } from "../skip-verdict.ts";

const facts = { browserScenarios: 0, appStarted: false };

describe("when the browser agent may answer skipped", () => {
  it("accepts it when no browser scenario exists and no app ran: a changed file under a web root can hold no page", () => {
    expect(skipAccepted(facts)).toEqual({ ok: true });
  });

  it("refuses it when an approved browser scenario exists", () => {
    const r = skipAccepted({ ...facts, browserScenarios: 2 });
    expect(r.ok).toBe(false);
    expect(r).toMatchObject({ reason: expect.stringContaining("2 approved browser scenarios") });
  });

  it("refuses it when the machine started the app or has a target for it", () => {
    expect(skipAccepted({ ...facts, appStarted: true }).ok).toBe(false);
  });
});
