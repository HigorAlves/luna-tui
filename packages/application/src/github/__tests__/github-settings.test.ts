import { describe, expect, it } from "vitest";

import { githubValues, trustedBotsOf } from "../github-settings.ts";

describe("githubValues", () => {
  it("trusts no bot until a person names one", () => {
    expect(githubValues.read({})).toEqual({ trustedBots: [] });
    expect(trustedBotsOf({})).toEqual([]);
  });

  it("keeps a named bot as its login, with the [bot] suffix and in lower case", () => {
    const stored = githubValues.patch({}, { trustedBots: ["CodeRabbitAI", "augmentcode[bot]"] });
    expect(stored).toEqual({ trustedBots: ["coderabbitai[bot]", "augmentcode[bot]"] });
    expect(trustedBotsOf(stored)).toEqual(["coderabbitai[bot]", "augmentcode[bot]"]);
  });

  it("refuses a name that is not a GitHub login, and a field it does not know", () => {
    expect(() => githubValues.patch({}, { trustedBots: ["rm -rf"] })).toThrow();
    expect(() => githubValues.patch({}, { trustAll: true })).toThrow();
  });

  it("reads a stored value that does not fit as no bot", () => {
    expect(trustedBotsOf({ trustedBots: "coderabbitai[bot]" })).toEqual([]);
  });
});
