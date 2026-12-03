import { describe, expect, it } from "vitest";

import { helperEnded } from "../helper-events.ts";

describe("the ui-designer's rows", () => {
  it("builds the helper_ended payload from the run's own numbers: tokens are input plus output, or null when the runtime did not count", () => {
    expect(helperEnded(2, 1, { outcome: "pass", usage: { tokens: { input: 300, output: 50 } } } as never, 12.34)).toEqual({ slice: 2, attempt: 1, outcome: "pass", tokens: 350, minutes: 12.3 });
    expect(helperEnded(3, 2, { outcome: "fail" } as never, 4)).toEqual({ slice: 3, attempt: 2, outcome: "fail", tokens: null, minutes: 4 });
  });
});
