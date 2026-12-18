import { describe, expect, it } from "vitest";

import { noFreezeSource } from "../freeze.ts";

describe("the freeze source", () => {
  it("answers none for noFreezeSource", async () => expect(await noFreezeSource().windows("/repo")).toEqual([]));
});
