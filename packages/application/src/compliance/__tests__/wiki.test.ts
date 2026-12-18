import { describe, expect, it } from "vitest";

import { WikiError, noWiki } from "../wiki.ts";

const SLUG = "acme/widgets";

describe("noWiki", () => {
  it("rejects every call with the reason", async () => {
    const wiki = noWiki("no git host");
    await expect(wiki.readPages(SLUG, "")).rejects.toThrow("no git host");
    await expect(wiki.writePages(SLUG, [], "m")).rejects.toBeInstanceOf(WikiError);
  });
});
