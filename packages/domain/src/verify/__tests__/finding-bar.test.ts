import { describe, expect, it } from "vitest";

import { FINDING_CONFIDENCE_BAR, holdBackUnsure } from "../finding-bar.ts";

const finding = (over: Record<string, unknown> = {}) => ({ path: "a.ts", line: 1, severity: "bug", title: "t", body: "b", confidence: 0.9, ...over }) as never;

describe("the confidence bar of a review finding", () => {
  it("keeps a finding at or over the bar as it is", () => {
    const at = finding({ confidence: FINDING_CONFIDENCE_BAR });
    expect(holdBackUnsure([at, finding({ confidence: 1 })])).toEqual([at, finding({ confidence: 1 })]);
  });

  it("turns a finding under the bar into a note for the report, whatever its severity, so it never reaches Build", () => {
    const [blocker, nit] = holdBackUnsure([finding({ severity: "blocker", confidence: 0.79 }), finding({ severity: "nit", confidence: 0.1 })]);
    expect(blocker).toMatchObject({ severity: "blocker", confidence: 0.79, review_note: true });
    expect(nit).toMatchObject({ review_note: true });
  });

  it("leaves the input as it was", () => {
    const low = finding({ confidence: 0.5 });
    holdBackUnsure([low]);
    expect((low as { review_note?: boolean }).review_note).toBeUndefined();
  });
});
